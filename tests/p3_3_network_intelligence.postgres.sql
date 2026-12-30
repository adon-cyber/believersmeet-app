\set ON_ERROR_STOP on

-- Disposable PostgreSQL 17 fixture. No connection to BelieversMeet Staging.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    email text,
    display_name text
);

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.church_organizations (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    branch_status text NOT NULL,
    PRIMARY KEY (organization_id, church_id),
    UNIQUE (church_id)
);

CREATE TABLE public.organization_memberships (
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    membership_status text NOT NULL,
    joined_at timestamptz,
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL,
    PRIMARY KEY (organization_id, user_id)
);

CREATE TABLE public.branch_memberships (
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    membership_status text NOT NULL,
    is_approved boolean NOT NULL,
    joined_at timestamptz,
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL,
    PRIMARY KEY (organization_id, church_id, user_id)
);

CREATE TABLE public.organization_role_assignments (
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    revoked_at timestamptz
);

CREATE TABLE public.branch_role_assignments (
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    revoked_at timestamptz
);

CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    name text NOT NULL,
    created_by uuid,
    leader_user_id uuid,
    group_admin_user_id uuid
);

CREATE TABLE public.group_members (
    group_id uuid NOT NULL,
    user_id uuid NOT NULL,
    status text NOT NULL,
    PRIMARY KEY (group_id, user_id)
);

CREATE TABLE private.church_attendance_sessions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    starts_at timestamptz NOT NULL,
    status text NOT NULL
);

CREATE TABLE private.church_attendance_records (
    id uuid PRIMARY KEY,
    session_id uuid NOT NULL,
    church_id uuid NOT NULL,
    profile_id uuid,
    attendance_status text NOT NULL
);

INSERT INTO public.church_organizations (id, name, status) VALUES
('20000000-0000-0000-0000-000000000001', 'Network One', 'active'),
('20000000-0000-0000-0000-000000000002', 'Small Network', 'active');

INSERT INTO public.churches (id, name, status) VALUES
('30000000-0000-0000-0000-000000000101', 'North Branch', 'approved'),
('30000000-0000-0000-0000-000000000102', 'East Branch', 'approved'),
('30000000-0000-0000-0000-000000000103', 'Small Branch', 'approved');

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_status) VALUES
('20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000101', 'approved'),
('20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000102', 'approved'),
('20000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000103', 'approved');

INSERT INTO public.profiles (id, status, is_blocked, email, display_name) VALUES
('10000000-0000-0000-0000-000000000001', 'active', false, 'owner@example.test', 'Network Owner'),
('10000000-0000-0000-0000-000000000002', 'active', false, 'admin@example.test', 'Network Administrator'),
('10000000-0000-0000-0000-000000000003', 'active', false, 'auditor@example.test', 'Network Auditor'),
('10000000-0000-0000-0000-000000000004', 'active', false, 'finance@example.test', 'Finance Viewer'),
('10000000-0000-0000-0000-000000000005', 'active', false, 'branch-admin@example.test', 'Branch Administrator'),
('10000000-0000-0000-0000-000000000006', 'active', true, 'blocked@example.test', 'Blocked Owner'),
('20000000-0000-0000-0000-000000000007', 'active', false, 'small-owner@example.test', 'Small Network Owner');

INSERT INTO public.profiles (id, status, is_blocked, email, display_name)
SELECT
    ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'active',
    false,
    'member-' || member_no::text || '@example.test',
    'Member ' || member_no::text
FROM pg_catalog.generate_series(1, 21) AS series(member_no);

INSERT INTO public.profiles (id, status, is_blocked, email, display_name)
SELECT
    ('b0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'active',
    false,
    'small-member-' || member_no::text || '@example.test',
    'Small Member ' || member_no::text
FROM pg_catalog.generate_series(1, 5) AS series(member_no);

INSERT INTO public.organization_memberships (
    organization_id, user_id, membership_status, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000005', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000006', 'active', pg_catalog.statement_timestamp(), 'active', false),
('20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000007', 'active', pg_catalog.statement_timestamp(), 'active', false);

INSERT INTO public.organization_memberships (
    organization_id, user_id, membership_status, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT
    '20000000-0000-0000-0000-000000000001',
    profile.id,
    'active',
    CASE
        WHEN member_no <= 12
            THEN pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '1 month' + interval '5 days'
        ELSE pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '2 months' + interval '5 days'
    END,
    'active',
    false
FROM pg_catalog.generate_series(1, 21) AS series(member_no)
JOIN public.profiles AS profile
  ON profile.id = ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid;

INSERT INTO public.organization_memberships (
    organization_id, user_id, membership_status, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT
    '20000000-0000-0000-0000-000000000002',
    profile.id,
    'active',
    pg_catalog.statement_timestamp(),
    'active',
    false
FROM pg_catalog.generate_series(1, 5) AS series(member_no)
JOIN public.profiles AS profile
  ON profile.id = ('b0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid;

INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, is_approved,
    joined_at, profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT
    '20000000-0000-0000-0000-000000000001',
    CASE WHEN member_no <= 12
         THEN '30000000-0000-0000-0000-000000000101'::uuid
         ELSE '30000000-0000-0000-0000-000000000102'::uuid END,
    ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'active',
    true,
    CASE
        WHEN member_no <= 12
            THEN pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '1 month' + interval '5 days'
        ELSE pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '2 months' + interval '5 days'
    END,
    'active',
    false
FROM pg_catalog.generate_series(1, 21) AS series(member_no);

INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, is_approved,
    joined_at, profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT
    '20000000-0000-0000-0000-000000000002',
    '30000000-0000-0000-0000-000000000103',
    ('b0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'active',
    true,
    pg_catalog.statement_timestamp(),
    'active',
    false
FROM pg_catalog.generate_series(1, 5) AS series(member_no);

INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, is_approved,
    joined_at, profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES (
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000101',
    '10000000-0000-0000-0000-000000000005',
    'active', true, pg_catalog.statement_timestamp(), 'active', false
);

INSERT INTO public.branch_role_assignments (
    organization_id, church_id, user_id, role_code, assignment_status, revoked_at
)
VALUES (
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000101',
    '10000000-0000-0000-0000-000000000005',
    'branch_admin', 'active', NULL
);

INSERT INTO public.organization_role_assignments (
    organization_id, user_id, role_code, assignment_status, revoked_at
)
VALUES
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'owner', 'active', NULL),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'administrator', 'active', NULL),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'auditor', 'active', NULL),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'finance_viewer', 'active', NULL),
('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000006', 'owner', 'active', NULL),
('20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000007', 'owner', 'active', NULL);

INSERT INTO public.groups (id, church_id, name) VALUES
('40000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000101', 'Confidential Group Alpha'),
('40000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000101', 'Confidential Group Beta'),
('40000000-0000-0000-0000-000000000003', '30000000-0000-0000-0000-000000000102', 'Confidential Group Gamma'),
('40000000-0000-0000-0000-000000000004', '30000000-0000-0000-0000-000000000103', 'Small Confidential Group');

INSERT INTO public.group_members (group_id, user_id, status)
SELECT
    CASE
        WHEN member_no <= 6 THEN '40000000-0000-0000-0000-000000000001'::uuid
        WHEN member_no <= 12 THEN '40000000-0000-0000-0000-000000000002'::uuid
        ELSE '40000000-0000-0000-0000-000000000003'::uuid
    END,
    ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'approved'
FROM pg_catalog.generate_series(1, 21) AS series(member_no);

INSERT INTO public.group_members (group_id, user_id, status)
SELECT
    '40000000-0000-0000-0000-000000000004',
    ('b0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'approved'
FROM pg_catalog.generate_series(1, 5) AS series(member_no);

INSERT INTO private.church_attendance_sessions (id, church_id, starts_at, status) VALUES
('50000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000101', pg_catalog.statement_timestamp() - interval '1 month', 'closed'),
('50000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000102', pg_catalog.statement_timestamp() - interval '2 months', 'closed');

INSERT INTO private.church_attendance_records (id, session_id, church_id, profile_id, attendance_status)
SELECT
    ('60000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    '50000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000101',
    ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'present'
FROM pg_catalog.generate_series(1, 12) AS series(member_no);

INSERT INTO private.church_attendance_records (id, session_id, church_id, profile_id, attendance_status)
SELECT
    ('70000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    '50000000-0000-0000-0000-000000000002',
    '30000000-0000-0000-0000-000000000102',
    ('a0000000-0000-0000-0000-' || pg_catalog.lpad(member_no::text, 12, '0'))::uuid,
    'absent'
FROM pg_catalog.generate_series(13, 21) AS series(member_no);

\ir ../supabase/migrations/20261230150000_p33_network_intelligence_foundation.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_ok boolean, p_message text)
RETURNS void LANGUAGE plpgsql AS $function$
BEGIN
    IF p_ok IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_denied(p_actor uuid, p_sql text)
RETURNS void LANGUAGE plpgsql AS $function$
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', p_actor::text, true);
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN SQLSTATE '42501' THEN
        RETURN;
    END;
    RAISE EXCEPTION 'Expected permission denial for actor %: %', p_actor, p_sql;
END;
$function$;

SELECT pg_temp.assert_true(
    NOT pg_catalog.has_function_privilege('authenticated', 'private.can_view_organization_intelligence(uuid)', 'EXECUTE')
    AND NOT pg_catalog.has_function_privilege('authenticated', 'private.organization_intelligence_eligible_branch_members(uuid)', 'EXECUTE'),
    'private eligibility and authorization helpers must not be directly executable'
);

SELECT pg_temp.assert_true(
    pg_catalog.has_function_privilege('authenticated', 'public.list_my_organization_intelligence_options()', 'EXECUTE')
    AND pg_catalog.has_function_privilege('authenticated', 'public.get_my_organization_intelligence(uuid,integer)', 'EXECUTE')
    AND NOT pg_catalog.has_function_privilege('anon', 'public.get_my_organization_intelligence(uuid,integer)', 'EXECUTE'),
    'only authenticated callers may execute the public analytics RPCs'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);

SELECT pg_temp.assert_true(
    (public.list_my_organization_intelligence_options()->0->>'organization_id')
        = '20000000-0000-0000-0000-000000000001',
    'Owner receives only their active eligible organization'
);

SELECT public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001', 6) AS intelligence \gset owner_

SELECT pg_temp.assert_true(
    (:'owner_intelligence'::jsonb->'overview'->>'active_members')::integer = 21
    AND (:'owner_intelligence'::jsonb->'overview'->>'approved_branches')::integer = 2,
    'organization-level active member and approved branch totals are correct'
);

SELECT pg_temp.assert_true(
    (:'owner_intelligence'::jsonb->'overview'->>'groups')::integer = 3
    AND (:'owner_intelligence'::jsonb->'overview'->>'group_participants')::integer = 21,
    'group totals include only approved participants from eligible branches'
);

SELECT pg_temp.assert_true(
    (:'owner_intelligence'::jsonb->'overview'->>'attendance_participants_90d')::integer = 12
    AND (:'owner_intelligence'::jsonb->'overview'->>'attendance_sessions_90d')::integer = 2
    AND (:'owner_intelligence'::jsonb->'overview'->>'attendance_mark_share_percent')::numeric = 57.1,
    'attendance metrics use closed sessions and eligible members only'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(:'owner_intelligence'::jsonb->'membership_trend') AS month_row(value)
         WHERE value->>'month' = pg_catalog.to_char(pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '1 month', 'YYYY-MM')
           AND (value->>'new_members')::integer = 12
           AND (value->>'suppressed')::boolean IS FALSE
    )
    AND EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(:'owner_intelligence'::jsonb->'membership_trend') AS month_row(value)
         WHERE value->>'month' = pg_catalog.to_char(pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '2 months', 'YYYY-MM')
           AND value->'new_members' = 'null'::jsonb
           AND (value->>'suppressed')::boolean IS TRUE
    ),
    'monthly joiner trend returns cohorts of 10 or more and suppresses smaller groups'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(:'owner_intelligence'::jsonb->'attendance_trend') AS month_row(value)
         WHERE value->>'month' = pg_catalog.to_char(pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '1 month', 'YYYY-MM')
           AND (value->>'participants')::integer = 12
           AND (value->>'suppressed')::boolean IS FALSE
    )
    AND EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(:'owner_intelligence'::jsonb->'attendance_trend') AS month_row(value)
         WHERE value->>'month' = pg_catalog.to_char(pg_catalog.date_trunc('month', pg_catalog.statement_timestamp()) - interval '2 months', 'YYYY-MM')
           AND value->'participants' = 'null'::jsonb
           AND (value->>'suppressed')::boolean IS TRUE
    ),
    'monthly attendance trend suppresses cohorts below ten'
);

SELECT pg_temp.assert_true(
    position('owner@example.test' IN :'owner_intelligence') = 0
    AND position('Member 1' IN :'owner_intelligence') = 0
    AND position('Confidential Group Alpha' IN :'owner_intelligence') = 0
    AND position('30000000-0000-0000-0000-000000000101' IN :'owner_intelligence') = 0
    AND position('user_id' IN :'owner_intelligence') = 0,
    'aggregate output contains no person, group or branch identities'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);
SELECT pg_temp.assert_true(
    (public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')->'overview'->>'active_members')::integer = 21,
    'Organization Auditor can read aggregates'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT pg_temp.assert_true(
    (public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')->'overview'->>'active_members')::integer = 21,
    'Organization Administrator can read aggregates'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
SELECT pg_temp.assert_true(
    public.list_my_organization_intelligence_options() = '[]'::jsonb,
    'Finance Viewer does not receive organization network intelligence access'
);
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000004',
    $sql$SELECT public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')$sql$
);

SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000005',
    $sql$SELECT public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')$sql$
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', false);
SELECT pg_temp.assert_true(
    public.list_my_organization_intelligence_options() = '[]'::jsonb,
    'blocked owner receives no analytics options'
);
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000006',
    $sql$SELECT public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')$sql$
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '20000000-0000-0000-0000-000000000007', false);
SELECT (public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000002')->'overview') AS overview \gset small_

SELECT pg_temp.assert_true(
    (:'small_overview'::jsonb)->'active_members' = 'null'::jsonb
    AND ((:'small_overview'::jsonb)->>'active_members_suppressed')::boolean IS TRUE
    AND (:'small_overview'::jsonb)->'groups' = 'null'::jsonb
    AND ((:'small_overview'::jsonb)->>'groups_suppressed')::boolean IS TRUE
    AND (:'small_overview'::jsonb)->'attendance_participants_90d' = 'null'::jsonb
    AND ((:'small_overview'::jsonb)->>'attendance_participants_suppressed')::boolean IS TRUE,
    'small organization metrics are suppressed rather than revealing small cohorts'
);

SELECT pg_temp.expect_denied(
    '20000000-0000-0000-0000-000000000007',
    $sql$SELECT public.get_my_organization_intelligence('20000000-0000-0000-0000-000000000001')$sql$
);

SELECT 'P3.3 PostgreSQL 17 privacy-preserving intelligence acceptance passed' AS result;
