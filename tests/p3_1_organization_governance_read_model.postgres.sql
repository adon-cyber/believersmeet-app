\set ON_ERROR_STOP on

-- Minimal PostgreSQL 17 contract fixture matching the M2.3/M2.4 columns used
-- by P3.1-A. This is disposable test data; it does not connect to Staging.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE private.organization_registration_applications (
    organization_id uuid PRIMARY KEY,
    application_status text NOT NULL
);

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text,
    email_confirmed_at timestamptz,
    confirmed_at timestamptz
);

CREATE TABLE private.organization_audit_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    branch_church_id uuid,
    actor_user_id uuid,
    target_user_id uuid,
    action text NOT NULL,
    details jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.organization_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.organization_audit_log FROM PUBLIC, anon, authenticated;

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
    username text,
    full_name text,
    display_name text,
    email text,
    role text NOT NULL DEFAULT 'member',
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false
);

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL
);

CREATE TABLE public.church_organizations (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    primary_church_id uuid NOT NULL,
    country_code text,
    billing_currency text NOT NULL DEFAULT 'UGX',
    status text NOT NULL DEFAULT 'active',
    created_by uuid,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    branch_code text,
    branch_status text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (organization_id, church_id),
    UNIQUE (church_id)
);

CREATE TABLE public.organization_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    membership_status text NOT NULL,
    membership_source text NOT NULL,
    invited_by uuid,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL,
    UNIQUE (organization_id, user_id)
);

CREATE TABLE public.branch_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    membership_status text NOT NULL,
    membership_source text NOT NULL,
    is_approved boolean NOT NULL DEFAULT false,
    is_billable_member boolean NOT NULL DEFAULT false,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL
);

CREATE TABLE public.organization_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    assignment_source text NOT NULL,
    granted_by uuid,
    grant_reason text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT now(),
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text
);

CREATE TABLE public.branch_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    assignment_source text NOT NULL,
    granted_by uuid,
    grant_reason text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT now(),
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text
);

CREATE UNIQUE INDEX organization_role_assignments_one_active_role
    ON public.organization_role_assignments (organization_id, user_id, role_code)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

CREATE UNIQUE INDEX branch_role_assignments_one_active_role
    ON public.branch_role_assignments (church_id, user_id, role_code)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

ALTER TABLE public.church_organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_organization_branches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_role_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_role_assignments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    public.church_organizations,
    public.church_organization_branches,
    public.organization_memberships,
    public.branch_memberships,
    public.organization_role_assignments,
    public.branch_role_assignments
FROM PUBLIC, anon, authenticated;

\ir ../supabase/migrations/20270101120000_p31_organization_governance_read_model.sql
\ir ../supabase/migrations/20270101130000_p31_organization_role_lifecycle.sql
\ir ../supabase/migrations/20270101140000_p31_branch_role_lifecycle.sql
\ir ../supabase/migrations/20270101150000_p31_governance_audit_read_model.sql
\ir ../supabase/migrations/20270101160000_p31_organization_member_invitations.sql

INSERT INTO public.profiles (id, username, full_name, display_name, email, status, is_blocked) VALUES
('00000000-0000-0000-0000-000000000001', 'owner-a', 'Owner A Full', 'Owner A', 'owner-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000002', 'admin-a', 'Admin A Full', 'Admin A', 'admin-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000003', 'auditor-a', 'Auditor A Full', 'Auditor A', 'auditor-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000004', 'finance-viewer-a', 'Finance Viewer A', 'Finance Viewer A', 'finance-viewer-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000005', 'branch-admin-a', 'Branch Admin A', 'Branch Admin A', 'branch-admin-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000006', 'member-a', 'Member A Full', 'Member A', 'member-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000007', 'stale-owner-a', 'Stale Owner A', 'Stale Owner A', 'stale-owner-a@example.test', 'active', false),
('00000000-0000-0000-0000-000000000008', 'blocked-owner-a', 'Blocked Owner A', 'Blocked Owner A', 'blocked-owner-a@example.test', 'active', true),
('00000000-0000-0000-0000-000000000009', 'owner-b', 'Owner B Full', 'Owner B', 'owner-b@example.test', 'active', false),
('00000000-0000-0000-0000-000000000013', 'legacy-owner', 'Legacy Owner Full', 'Legacy Owner', 'legacy-owner@example.test', 'active', false);

INSERT INTO public.churches (id, name) VALUES
('20000000-0000-0000-0000-000000000001', 'Amen Miracle Primary'),
('20000000-0000-0000-0000-000000000002', 'Amen Miracle East'),
('20000000-0000-0000-0000-000000000003', 'Other Organization Primary'),
('20000000-0000-0000-0000-000000000004', 'Legacy Independent Primary');

INSERT INTO public.church_organizations (id, name, primary_church_id, billing_currency, status) VALUES
('10000000-0000-0000-0000-000000000001', 'Amen Miracle Organization', '20000000-0000-0000-0000-000000000001', 'UGX', 'active'),
('10000000-0000-0000-0000-000000000002', 'Other Organization', '20000000-0000-0000-0000-000000000003', 'UGX', 'active'),
('10000000-0000-0000-0000-000000000003', 'Legacy Independent Church', '20000000-0000-0000-0000-000000000004', 'UGX', 'active');

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_code, branch_status) VALUES
('10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'HQ', 'approved'),
('10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', 'EAST', 'approved'),
('10000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000003', 'HQ', 'approved'),
('10000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000004', 'HQ', 'approved');

INSERT INTO private.organization_registration_applications (organization_id, application_status)
VALUES ('10000000-0000-0000-0000-000000000002', 'approved');


INSERT INTO public.organization_memberships (
    id, organization_id, user_id, membership_status, membership_source,
    profile_status_snapshot, profile_is_blocked_snapshot
) VALUES
('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000002', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000003', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000005', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000006', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000007', 'active', 'administrator_assignment', 'inactive', false),
('30000000-0000-0000-0000-000000000008', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000008', 'active', 'administrator_assignment', 'active', true),
('30000000-0000-0000-0000-000000000009', '10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000009', 'active', 'administrator_assignment', 'active', false),
('30000000-0000-0000-0000-000000000010', '10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000013', 'active', 'administrator_assignment', 'active', false);

INSERT INTO public.branch_memberships (
    id, organization_id, church_id, user_id, membership_status, membership_source,
    is_approved, is_billable_member, profile_status_snapshot, profile_is_blocked_snapshot
) VALUES
('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000005', 'active', 'administrator_assignment', true, false, 'active', false),
('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000006', 'active', 'administrator_assignment', true, true, 'active', false),
('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'active', 'administrator_assignment', true, false, 'active', false),
('40000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000006', 'active', 'administrator_assignment', true, true, 'active', false),
('40000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000008', 'active', 'administrator_assignment', true, false, 'active', true);

INSERT INTO public.organization_role_assignments (
    id, organization_id, user_id, role_code, assignment_status, assignment_source, grant_reason
) VALUES
('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'owner', 'active', 'administrator_assignment', 'Initial owner'),
('50000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000002', 'administrator', 'active', 'administrator_assignment', 'Organization admin'),
('50000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000003', 'auditor', 'active', 'administrator_assignment', 'Read-only audit role'),
('50000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', 'finance_viewer', 'active', 'administrator_assignment', 'Aggregate finance role'),
('50000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000007', 'owner', 'active', 'administrator_assignment', 'Stale global eligibility snapshot'),
('50000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-000000000008', 'owner', 'active', 'administrator_assignment', 'Blocked profile'),
('50000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000009', 'owner', 'active', 'administrator_assignment', 'Other organization owner'),
('50000000-0000-0000-0000-000000000099', '10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000013', 'owner', 'active', 'administrator_assignment', 'Legacy independent church owner');

INSERT INTO public.branch_role_assignments (
    id, organization_id, church_id, user_id, role_code, assignment_status, assignment_source, grant_reason
) VALUES
('60000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000005', 'branch_admin', 'active', 'administrator_assignment', 'Primary branch administrator'),
('60000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'branch_admin', 'active', 'administrator_assignment', 'Organization Administrator delegated to East branch');

-- Non-governance events must never appear in the governance history RPC.
INSERT INTO private.organization_audit_log (
    organization_id, branch_church_id, actor_user_id, target_user_id, action, details
)
VALUES (
    '10000000-0000-0000-0000-000000000001',
    NULL,
    '00000000-0000-0000-0000-000000000001',
    NULL,
    'finance_period_closed',
    jsonb_build_object('reason', 'Sensitive finance event must remain outside governance history')
);

-- Verify the definer, fixed search_path, least-privilege EXECUTE grant,
-- and lack of direct client SELECT grants on M2 governance tables.
DO $test$
DECLARE
    v_security_definer boolean;
    v_config text[];
BEGIN
    SELECT procedure.prosecdef, procedure.proconfig
      INTO v_security_definer, v_config
      FROM pg_catalog.pg_proc AS procedure
      JOIN pg_catalog.pg_namespace AS namespace
        ON namespace.oid = procedure.pronamespace
     WHERE namespace.nspname = 'public'
       AND procedure.proname = 'get_my_organization_governance_directory'
       AND pg_catalog.pg_get_function_identity_arguments(procedure.oid) = 'p_organization_id uuid';

    IF v_security_definer IS DISTINCT FROM true
       OR NOT (COALESCE(v_config, ARRAY[]::text[]) @> ARRAY['search_path=""']) THEN
        RAISE EXCEPTION 'P3.1-A: governance directory must be SECURITY DEFINER with an empty search_path.';
    END IF;

    IF NOT has_function_privilege('authenticated', 'public.get_my_organization_governance_directory(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.get_my_organization_governance_directory(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P3.1-A: only authenticated clients may execute the governance directory RPC.';
    END IF;

    IF has_table_privilege('authenticated', 'public.organization_memberships', 'SELECT')
       OR has_table_privilege('authenticated', 'public.branch_memberships', 'SELECT')
       OR has_table_privilege('authenticated', 'public.organization_role_assignments', 'SELECT')
       OR has_table_privilege('authenticated', 'public.branch_role_assignments', 'SELECT') THEN
        RAISE EXCEPTION 'P3.1-A: direct client table SELECT access must remain revoked.';
    END IF;
END;
$test$;

-- Seed a non-governance audit event to prove the P3.1-E RPC filters its feed.
INSERT INTO private.organization_audit_log (
    organization_id, branch_church_id, actor_user_id, target_user_id, action, details
)
VALUES (
    '10000000-0000-0000-0000-000000000001',
    NULL,
    '00000000-0000-0000-0000-000000000001',
    NULL,
    'donation_refund_approved',
    jsonb_build_object('reason', 'Sensitive payment operation reason must not appear in governance history')
);

SET ROLE authenticated;

-- Owner can read the selected organization, its branches and memberships.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_test$
DECLARE
    v_directory jsonb;
    v_branch_admin jsonb;
BEGIN
    v_directory := public.get_my_organization_governance_directory(
        '10000000-0000-0000-0000-000000000001'
    );

    IF v_directory #>> '{organization,name}' <> 'Amen Miracle Organization'
       OR jsonb_array_length(v_directory->'branches') <> 2
       OR jsonb_array_length(v_directory->'members') <> 8 THEN
        RAISE EXCEPTION 'P3.1-A: owner did not receive the correct organization-scoped directory.';
    END IF;

    SELECT member.value
      INTO v_branch_admin
      FROM jsonb_array_elements(v_directory->'members') AS member(value)
     WHERE member.value->>'email' = 'branch-admin-a@example.test';

    IF v_branch_admin IS NULL
       OR jsonb_array_length(v_branch_admin->'branch_memberships') <> 1
       OR v_branch_admin #>> '{branch_memberships,0,church_id}' <> '20000000-0000-0000-0000-000000000001'
       OR v_branch_admin #>> '{branch_memberships,0,roles,0,role_code}' <> 'branch_admin' THEN
        RAISE EXCEPTION 'P3.1-A: branch membership or role was not scoped to its explicitly assigned branch.';
    END IF;

    IF v_directory::text LIKE '%Other Organization%'
       OR v_directory::text LIKE '%owner-b@example.test%' THEN
        RAISE EXCEPTION 'P3.1-A: the directory leaked another organization.';
    END IF;

    IF v_directory::text ~* '(pastoral_care|note_text|donor|payment_credentials|private_messages)' THEN
        RAISE EXCEPTION 'P3.1-A: the directory exposed restricted ministry or financial content.';
    END IF;
END;
$owner_test$;

-- Administrator has the same read-only directory surface.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $admin_test$
DECLARE
    v_directory jsonb;
BEGIN
    v_directory := public.get_my_organization_governance_directory(
        '10000000-0000-0000-0000-000000000001'
    );
    IF v_directory->'organization'->>'id' <> '10000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'P3.1-A: active Organization Administrator could not read their own directory.';
    END IF;
END;
$admin_test$;

-- Branch Admin, Auditor, Finance Viewer and ordinary organization members
-- do not receive the people-management directory.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $branch_admin_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: branch-only administrator unexpectedly read the organization directory.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$branch_admin_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $auditor_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: Auditor unexpectedly read the people-management directory.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$auditor_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
DO $finance_viewer_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: Finance Viewer unexpectedly read the people-management directory.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$finance_viewer_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000006', false);
DO $member_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: ordinary organization member unexpectedly read the directory.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$member_denied$;

-- Even an Owner cannot substitute a different organization ID.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $cross_org_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000002');
        RAISE EXCEPTION 'P3.1-A: Owner crossed organization boundaries.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$cross_org_denied$;

-- Current profile state and both M2.4 account snapshots must be eligible.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000007', false);
DO $stale_snapshot_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: Owner with stale account snapshot unexpectedly retained directory access.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$stale_snapshot_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000008', false);
DO $blocked_profile_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_directory('10000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'P3.1-A: blocked Owner unexpectedly retained directory access.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$blocked_profile_denied$;

-- The options RPC derives all selectable organizations from auth.uid().
-- It must never return another organization or expose people to non-governance roles.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_options$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000001'
       OR v_options::text LIKE '%Other Organization%' THEN
        RAISE EXCEPTION 'P3.1-A: Owner received an invalid organization selector list.';
    END IF;
END;
$owner_options$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', false);
DO $registered_parent_single_branch_options$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000002' THEN
        RAISE EXCEPTION 'P3.1-A: registered parent organization Owner received governance navigation from its first branch.';
    END IF;
END;
$registered_parent_single_branch_options$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000013', false);
DO $single_branch_independent_owner_options_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-A: independent single-branch church Owner received new organization governance navigation.';
    END IF;
END;
$single_branch_independent_owner_options_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $admin_options$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'P3.1-A: Administrator did not receive only their governed organization.';
    END IF;
END;
$admin_options$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $auditor_options_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-A: Auditor received a people-management organization selector.';
    END IF;
END;
$auditor_options_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
DO $finance_viewer_options_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-A: Finance Viewer received a people-management organization selector.';
    END IF;
END;
$finance_viewer_options_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000008', false);
DO $blocked_options_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-A: blocked account received an organization selector.';
    END IF;
END;
$blocked_options_denied$;

-- P3.1-B role lifecycle is authorized, auditable, and cannot remove the last owner.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $admin_cannot_grant_admin$
BEGIN
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000006',
            'administrator',
            'grant',
            'Test role grant for administrator escalation'
        );
        RAISE EXCEPTION 'P3.1-B: Administrator unexpectedly granted an Administrator role.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$admin_cannot_grant_admin$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $branch_admin_cannot_manage_org_roles$
BEGIN
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000006',
            'auditor',
            'grant',
            'Test role grant by branch-only admin'
        );
        RAISE EXCEPTION 'P3.1-B: Branch Admin unexpectedly changed an organization role.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$branch_admin_cannot_manage_org_roles$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $auditor_cannot_manage_org_roles$
BEGIN
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000006',
            'finance_viewer',
            'grant',
            'Test role grant by Auditor'
        );
        RAISE EXCEPTION 'P3.1-B: Auditor unexpectedly changed an organization role.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$auditor_cannot_manage_org_roles$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_role_lifecycle$
DECLARE
    v_result jsonb;
BEGIN
    -- Self-escalation is prohibited even for an Owner.
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000001',
            'auditor',
            'grant',
            'Test self role escalation prevention'
        );
        RAISE EXCEPTION 'P3.1-B: Owner unexpectedly changed their own role.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Owner role is excluded from the generic mutation RPC.
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000002',
            'owner',
            'revoke',
            'Test owner revocation exclusion'
        );
        RAISE EXCEPTION 'P3.1-B: generic role RPC unexpectedly changed an Owner role.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    -- Grant is audited exactly once; retry is idempotent and does not duplicate.
    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'auditor',
        'grant',
        'Test approved governance role grant'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-B: Owner could not grant an Auditor role.';
    END IF;

    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'auditor',
        'grant',
        'Test repeat of existing governance role grant'
    );
    IF v_result->>'status' <> 'already_assigned' THEN
        RAISE EXCEPTION 'P3.1-B: repeated role grant was not idempotent.';
    END IF;

    -- Owner can grant an Administrator; only an Owner can do so.
    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'administrator',
        'grant',
        'Owner approved new organization administrator'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-B: Owner could not grant an Administrator role.';
    END IF;

    -- An organization role cannot be granted to a user who belongs only to another organization.
    BEGIN
        PERFORM public.manage_my_organization_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000009',
            'auditor',
            'grant',
            'Test cross organization role grant denial'
        );
        RAISE EXCEPTION 'P3.1-B: cross-organization role grant unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$owner_role_lifecycle$;

-- Administrators may manage routine Auditor/Finance Viewer roles only.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $admin_role_lifecycle$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'finance_viewer',
        'grant',
        'Administrator approved aggregate finance view'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-B: Administrator could not grant Finance Viewer.';
    END IF;

    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'auditor',
        'suspend',
        'Temporary governance role suspension'
    );
    IF v_result->>'assignment_status' <> 'suspended' THEN
        RAISE EXCEPTION 'P3.1-B: Auditor role was not suspended.';
    END IF;

    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'auditor',
        'reactivate',
        'Approved return to governance auditor duties'
    );
    IF v_result->>'assignment_status' <> 'active' THEN
        RAISE EXCEPTION 'P3.1-B: suspended Auditor role was not reactivated.';
    END IF;

    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'finance_viewer',
        'revoke',
        'Finance viewer access no longer required'
    );
    IF v_result->>'assignment_status' <> 'revoked' THEN
        RAISE EXCEPTION 'P3.1-B: Finance Viewer revocation did not return the revoked state.';
    END IF;

    -- A revoked grant requires a new grant; it is never silently reactivated.
    v_result := public.manage_my_organization_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'finance_viewer',
        'grant',
        'New approved finance viewer assignment after revocation'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-B: new grant after revocation did not create a new assignment.';
    END IF;

END;
$admin_role_lifecycle$;

-- P3.1-D: branch-role changes follow the exact branch delegation boundary.
-- Organization Administrator user 2 has Branch Admin only in the East branch.

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $admin_wrong_branch_denied$
BEGIN
    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000006',
            'deacon',
            'grant',
            'Attempt to operate outside delegated branch'
        );
        RAISE EXCEPTION 'P3.1-D: Administrator acted in a branch without delegation.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$admin_wrong_branch_denied$;

DO $admin_cannot_grant_branch_admin$
BEGIN
    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '00000000-0000-0000-0000-000000000006',
            'branch_admin',
            'grant',
            'Attempt to grant branch admin as organization admin'
        );
        RAISE EXCEPTION 'P3.1-D: Administrator unexpectedly granted Branch Admin.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$admin_cannot_grant_branch_admin$;

DO $admin_delegated_branch_lifecycle$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'pastor',
        'grant',
        'Delegated East branch pastor assignment'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-D: delegated Administrator could not grant Pastor in the authorized branch.';
    END IF;

    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'event_manager',
        'grant',
        'Delegated East branch event manager assignment'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-D: delegated Administrator could not grant Event Manager in the authorized branch.';
    END IF;

    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'event_manager',
        'suspend',
        'Temporarily suspend East event manager'
    );
    IF v_result->>'assignment_status' <> 'suspended' THEN
        RAISE EXCEPTION 'P3.1-D: delegated Administrator could not suspend Event Manager.';
    END IF;

    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'event_manager',
        'reactivate',
        'Restore East event manager access'
    );
    IF v_result->>'assignment_status' <> 'active' THEN
        RAISE EXCEPTION 'P3.1-D: delegated Administrator could not reactivate Event Manager.';
    END IF;

    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'event_manager',
        'revoke',
        'Remove East event manager assignment'
    );
    IF v_result->>'assignment_status' <> 'revoked' THEN
        RAISE EXCEPTION 'P3.1-D: delegated Administrator could not revoke Event Manager.';
    END IF;
END;
$admin_delegated_branch_lifecycle$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $branch_admin_without_org_role_denied$
BEGIN
    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000006',
            'deacon',
            'grant',
            'Attempt by branch only administrator'
        );
        RAISE EXCEPTION 'P3.1-D: Branch Admin without organization role unexpectedly managed P3.1 governance.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$branch_admin_without_org_role_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000006', false);
DO $ordinary_member_branch_denied$
BEGIN
    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '00000000-0000-0000-0000-000000000006',
            'group_leader',
            'grant',
            'Attempt by ordinary organization member'
        );
        RAISE EXCEPTION 'P3.1-D: ordinary member unexpectedly managed branch roles.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$ordinary_member_branch_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_branch_role_lifecycle$
DECLARE
    v_result jsonb;
BEGIN
    -- Owners can grant Branch Admin and ministry roles for an approved branch.
    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000006',
        'branch_admin',
        'grant',
        'Owner delegated primary branch administrator'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-D: Owner could not grant Branch Admin.';
    END IF;

    -- Owner may manage a branch even without a personal branch membership.
    v_result := public.manage_my_branch_role_assignment(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        '00000000-0000-0000-0000-000000000006',
        'deacon',
        'grant',
        'Owner assigned East branch deacon'
    );
    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-D: Owner could not manage mapped branch without branch membership.';
    END IF;

    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000003',
            '00000000-0000-0000-0000-000000000009',
            'deacon',
            'grant',
            'Cross organization branch assignment attempt'
        );
        RAISE EXCEPTION 'P3.1-D: Owner unexpectedly managed branch in another organization.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '00000000-0000-0000-0000-000000000008',
            'pastor',
            'grant',
            'Blocked member branch role assignment attempt'
        );
        RAISE EXCEPTION 'P3.1-D: Owner unexpectedly assigned branch role to blocked account.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.manage_my_branch_role_assignment(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '00000000-0000-0000-0000-000000000009',
            'pastor',
            'grant',
            'Target has no explicit membership in this branch'
        );
        RAISE EXCEPTION 'P3.1-D: Owner unexpectedly assigned branch role without branch membership.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$owner_branch_role_lifecycle$;

-- P3.1-E: governance history is permission-filtered, paginated and redacted by role.
-- At this point the fixture has 7 organization-role and 7 branch-role audit rows.

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_audit_history$
DECLARE
    v_options jsonb;
    v_page jsonb;
    v_second_page jsonb;
    v_before timestamptz;
    v_before_id uuid;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'P3.1-E: Owner did not receive exactly their governance audit option.';
    END IF;

    v_page := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 5
    );
    IF v_page->>'can_view_reasons' <> 'true'
       OR jsonb_array_length(v_page->'items') <> 5
       OR v_page->>'has_more' <> 'true'
       OR v_page->'next_cursor' IS NULL THEN
        RAISE EXCEPTION 'P3.1-E: Owner audit page, reason access or cursor is incorrect.';
    END IF;

    IF COALESCE(v_page #>> '{items,0,reason}', '') = '' THEN
        RAISE EXCEPTION 'P3.1-E: Owner did not receive a recorded governance reason.';
    END IF;

    v_before := (v_page #>> '{next_cursor,created_at}')::timestamptz;
    v_before_id := (v_page #>> '{next_cursor,id}')::uuid;
    v_second_page := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', v_before, v_before_id, 5
    );

    IF jsonb_array_length(v_second_page->'items') <> 5 THEN
        RAISE EXCEPTION 'P3.1-E: second audit page did not return the next five records.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_page->'items') AS first_item
        JOIN jsonb_array_elements(v_second_page->'items') AS second_item
          ON first_item->>'event_id' = second_item->>'event_id'
    ) THEN
        RAISE EXCEPTION 'P3.1-E: keyset pagination returned a duplicate audit event.';
    END IF;
END;
$owner_audit_history$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000013', false);
DO $single_branch_independent_owner_audit_options_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-E: independent single-branch church Owner received new organization audit navigation.';
    END IF;
END;
$single_branch_independent_owner_audit_options_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $auditor_audit_history$
DECLARE
    v_options jsonb;
    v_page jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'P3.1-E: Auditor did not receive the permitted audit-only organization option.';
    END IF;

    v_page := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 100
    );
    IF v_page->>'can_view_reasons' <> 'false'
       OR jsonb_array_length(v_page->'items') < 10 THEN
        RAISE EXCEPTION 'P3.1-E: Auditor audit history is unavailable or incorrectly privileged.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_page->'items') AS item
        WHERE item->>'reason' IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'P3.1-E: Auditor received a free-text governance reason.';
    END IF;

    IF v_page::text ~* '(grant reason|handover to the approved successor|viewer access no longer required)' THEN
        RAISE EXCEPTION 'P3.1-E: Auditor response contains a free-text audit reason.';
    END IF;

    IF v_page::text LIKE '%donation_refund_approved%'
       OR v_page::text LIKE '%Sensitive payment operation reason must not appear%' THEN
        RAISE EXCEPTION 'P3.1-E: non-governance payment audit data leaked into the governance history.';
    END IF;

    IF jsonb_array_length(v_page->'items') <> 14 THEN
        RAISE EXCEPTION 'P3.1-E: governance history did not return exactly the expected governance-only event count.';
    END IF;
END;
$auditor_audit_history$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
DO $finance_viewer_audit_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-E: Finance Viewer unexpectedly received governance audit access.';
    END IF;

    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: Finance Viewer unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$finance_viewer_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $branch_admin_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: branch-only administrator unexpectedly read organization history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$branch_admin_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', false);
DO $other_org_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: Owner from another organization crossed organization boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$other_org_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000008', false);
DO $blocked_owner_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: blocked Owner unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$blocked_owner_audit_denied$;

DO $audit_empty_page_and_invalid_cursor$
DECLARE
    v_page jsonb;
BEGIN
    -- Use the active Organization Owner fixture identity for this final page-shape check.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
    v_page := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 1
    );
    IF jsonb_array_length(v_page->'items') <> 1 THEN
        RAISE EXCEPTION 'P3.1-E: single-item page size was not honoured.';
    END IF;

    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001',
            NULL,
            '00000000-0000-0000-0000-000000000001',
            25
        );
        RAISE EXCEPTION 'P3.1-E: mismatched pagination cursor was accepted.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;
END;
$audit_empty_page_and_invalid_cursor$;

-- An Owner can atomically hand over ownership to an active organization member.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
DO $owner_transfer$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.transfer_my_organization_ownership(
        '10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000002',
        'Founder handover to the approved successor'
    );

    IF v_result->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-B: ownership handover did not succeed.';
    END IF;
END;
$owner_transfer$;

-- The new Owner must not hand ownership to a blocked/ineligible member.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $blocked_owner_transfer_denied$
BEGIN
    BEGIN
        PERFORM public.transfer_my_organization_ownership(
            '10000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000008',
            'Attempted transfer to a blocked account'
        );
        RAISE EXCEPTION 'P3.1-B: ownership transfer to blocked account unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$blocked_owner_transfer_denied$;

-- The incoming Owner now has the governance options; the outgoing Owner does not.
DO $owner_transfer_visibility$
DECLARE
    v_old_owner_options jsonb;
    v_new_owner_options jsonb;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
    v_old_owner_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_old_owner_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-B: outgoing Owner retained governance navigation after handover.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
    v_new_owner_options := public.list_my_organization_governance_options();
    IF jsonb_array_length(v_new_owner_options) <> 1 THEN
        RAISE EXCEPTION 'P3.1-B: incoming Owner did not receive governance navigation after handover.';
    END IF;
END;
$owner_transfer_visibility$;

RESET ROLE;

DO $p31b_final_assertions$
DECLARE
    v_audit_count integer;
    v_active_owner_count integer;
    v_old_owner_active integer;
    v_new_owner_active integer;
    v_active_auditors integer;
    v_active_finance_viewers integer;
    v_revoked_finance_viewers integer;
    v_active_administrators integer;
    v_branch_audit_count integer;
    v_primary_branch_admins integer;
    v_east_branch_admins integer;
    v_east_pastors integer;
    v_east_deacons integer;
    v_east_event_managers_active integer;
    v_east_event_managers_revoked integer;
BEGIN
    SELECT count(*)::integer INTO v_audit_count
      FROM private.organization_audit_log
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND (action LIKE 'organization_role_%' OR action = 'organization_owner_transferred');

    IF v_audit_count <> 8 THEN
        RAISE EXCEPTION 'P3.1-B: successful governance changes did not produce exactly one audit row each (expected 8, got %).', v_audit_count;
    END IF;

    SELECT count(*)::integer INTO v_active_owner_count
      FROM public.organization_role_assignments AS assignment
      JOIN public.profiles AS profile ON profile.id = assignment.user_id
      JOIN public.organization_memberships AS membership
        ON membership.organization_id = assignment.organization_id
       AND membership.user_id = assignment.user_id
     WHERE assignment.organization_id = '10000000-0000-0000-0000-000000000001'
       AND assignment.role_code = 'owner'
       AND assignment.assignment_status = 'active'
       AND assignment.revoked_at IS NULL
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND membership.membership_status = 'active'
       AND membership.profile_status_snapshot = 'active'
       AND membership.profile_is_blocked_snapshot IS FALSE;

    SELECT count(*)::integer INTO v_old_owner_active
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000001'
       AND role_code = 'owner'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_new_owner_active
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000002'
       AND role_code = 'owner'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_active_auditors
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'auditor'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_active_finance_viewers
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'finance_viewer'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_revoked_finance_viewers
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'finance_viewer'
       AND assignment_status = 'revoked'
       AND revoked_at IS NOT NULL;

    SELECT count(*)::integer INTO v_active_administrators
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'administrator'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    IF v_active_owner_count < 1
       OR v_old_owner_active <> 0
       OR v_new_owner_active <> 1
       OR v_active_auditors <> 1
       OR v_active_finance_viewers <> 1
       OR v_revoked_finance_viewers <> 1
       OR v_active_administrators <> 1 THEN
        RAISE EXCEPTION 'P3.1-B: final role lifecycle or Owner continuity state is incorrect.';
    END IF;

    SELECT count(*)::integer INTO v_branch_audit_count
      FROM private.organization_audit_log
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND action LIKE 'branch_role_%';

    SELECT count(*)::integer INTO v_primary_branch_admins
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'branch_admin'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_east_branch_admins
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000002'
       AND role_code = 'branch_admin'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_east_pastors
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'pastor'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_east_deacons
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'deacon'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_east_event_managers_active
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'event_manager'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    SELECT count(*)::integer INTO v_east_event_managers_revoked
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000006'
       AND role_code = 'event_manager'
       AND assignment_status = 'revoked'
       AND revoked_at IS NOT NULL;

    IF v_branch_audit_count <> 7
       OR v_primary_branch_admins <> 1
       OR v_east_branch_admins <> 1
       OR v_east_pastors <> 1
       OR v_east_deacons <> 1
       OR v_east_event_managers_active <> 0
       OR v_east_event_managers_revoked <> 1 THEN
        RAISE EXCEPTION 'P3.1-D: final branch role state or audit count is incorrect.';
    END IF;

    IF has_table_privilege('authenticated', 'private.organization_audit_log', 'SELECT') THEN
        RAISE EXCEPTION 'P3.1-D: audit log became readable directly by authenticated clients.';
    END IF;
END;
$p31b_final_assertions$;

-- Add a clean ordinary organization member only for the P3.1-E denial tests.
-- Keeping this seed after the P3.1-A/B/D fixture avoids changing earlier
-- directory membership-count and role-lifecycle expectations.
INSERT INTO public.profiles (
    id, username, full_name, display_name, email, status, is_blocked
)
VALUES (
    '00000000-0000-0000-0000-000000000010',
    'member-b',
    'Member B Full',
    'Member B',
    'member-b@example.test',
    'active',
    false
);

INSERT INTO public.organization_memberships (
    id, organization_id, user_id, membership_status, membership_source,
    profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES (
    '30000000-0000-0000-0000-000000000010',
    '10000000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000010',
    'active',
    'administrator_assignment',
    'active',
    false
);

SET ROLE authenticated;

-- P3.1-E: Governance history is limited to Owners, Administrators and Auditors.
-- Owners/Admins can view reasons. Auditors receive the same event stream without
-- free-text reasons. Finance Viewers, ordinary members, blocked and stale users
-- cannot enumerate or read the governance audit history.

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $owner_audit_history$
DECLARE
    v_options jsonb;
    v_history jsonb;
    v_first jsonb;
    v_second jsonb;
    v_empty jsonb;
    v_first_ids jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'P3.1-E: Owner did not receive exactly their governance audit option.';
    END IF;

    v_history := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
    );
    IF v_history->>'can_view_reasons' <> 'true'
       OR jsonb_array_length(v_history->'items') < 15
       OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_history->'items') AS item
            WHERE item->>'action' = 'finance_period_closed'
       )
       OR NOT EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_history->'items') AS item
            WHERE item->>'reason' IS NOT NULL
       ) THEN
        RAISE EXCEPTION 'P3.1-E: Owner audit history is missing governance actions/reasons or includes a non-governance event.';
    END IF;

    v_first := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 3
    );
    IF jsonb_array_length(v_first->'items') <> 3
       OR v_first->>'has_more' <> 'true'
       OR v_first->'next_cursor' IS NULL THEN
        RAISE EXCEPTION 'P3.1-E: first audit page did not return a valid continuation cursor.';
    END IF;

    SELECT jsonb_agg(item->>'event_id')
      INTO v_first_ids
      FROM jsonb_array_elements(v_first->'items') AS item;

    v_second := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001',
        (v_first #>> '{next_cursor,created_at}')::timestamptz,
        (v_first #>> '{next_cursor,id}')::uuid,
        3
    );
    IF jsonb_array_length(v_second->'items') <> 3
       OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_second->'items') AS item
            WHERE v_first_ids @> jsonb_build_array(item->>'event_id')
       ) THEN
        RAISE EXCEPTION 'P3.1-E: audit cursor pagination returned duplicate or missing events.';
    END IF;

    v_empty := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001',
        '1900-01-01 00:00:00+00'::timestamptz,
        'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid,
        10
    );
    IF jsonb_array_length(v_empty->'items') <> 0
       OR v_empty->>'has_more' <> 'false'
       OR v_empty->>'next_cursor' IS NOT NULL THEN
        RAISE EXCEPTION 'P3.1-E: empty audit page did not return a clean empty result.';
    END IF;
END;
$owner_audit_history$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $auditor_audit_history$
DECLARE
    v_options jsonb;
    v_history jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 1 THEN
        RAISE EXCEPTION 'P3.1-E: Auditor did not receive their permitted audit option.';
    END IF;

    v_history := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
    );
    IF v_history->>'can_view_reasons' <> 'false'
       OR jsonb_array_length(v_history->'items') < 15
       OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_history->'items') AS item
            WHERE item->>'reason' IS NOT NULL
       ) THEN
        RAISE EXCEPTION 'P3.1-E: Auditor audit history exposed a reason or omitted permitted event metadata.';
    END IF;
END;
$auditor_audit_history$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
DO $finance_viewer_audit_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 0 THEN
        RAISE EXCEPTION 'P3.1-E: Finance Viewer unexpectedly received governance audit access.';
    END IF;
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: Finance Viewer unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$finance_viewer_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000010', false);
DO $ordinary_member_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: ordinary member unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$ordinary_member_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000008', false);
DO $blocked_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: blocked account unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$blocked_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000007', false);
DO $stale_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: stale eligibility snapshot unexpectedly read governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$stale_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', false);
DO $other_organization_audit_denied$
DECLARE
    v_options jsonb;
BEGIN
    v_options := public.list_my_organization_audit_options();
    IF jsonb_array_length(v_options) <> 1
       OR v_options #>> '{0,organization_id}' <> '10000000-0000-0000-0000-000000000002' THEN
        RAISE EXCEPTION 'P3.1-E: registered parent organization Owner received governance audit navigation from its first branch.';
    END IF;
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: another organization Owner crossed organization audit boundaries.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$other_organization_audit_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $branch_admin_audit_denied$
BEGIN
    BEGIN
        PERFORM public.get_my_organization_governance_audit(
            '10000000-0000-0000-0000-000000000001', NULL, NULL, 25
        );
        RAISE EXCEPTION 'P3.1-E: branch-only Administrator unexpectedly read organization governance history.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$branch_admin_audit_denied$;

RESET ROLE;

-- P3.1-F privileged fixture setup. User 11 is an Organization Administrator
-- delegated as Branch Admin only in the East branch. User 12 is a new, unverified
-- invitee with no organization or branch membership yet.
INSERT INTO public.profiles (
    id, username, full_name, display_name, email, role, status, is_blocked
)
VALUES
(
    '00000000-0000-0000-0000-000000000011',
    'invite-admin-a',
    'Invitation Admin A',
    'Invitation Admin A',
    'invite-admin@example.test',
    'church_admin',
    'active',
    false
),
(
    '00000000-0000-0000-0000-000000000012',
    'invitee-a',
    'Invitee A',
    'Invitee A',
    'invitee@example.test',
    'member',
    'active',
    false
);

INSERT INTO public.organization_memberships (
    id, organization_id, user_id, membership_status, membership_source,
    profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES (
    '30000000-0000-0000-0000-000000000011',
    '10000000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000011',
    'active',
    'administrator_assignment',
    'active',
    false
);

INSERT INTO public.branch_memberships (
    id, organization_id, church_id, user_id, membership_status, membership_source,
    is_approved, is_billable_member, profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES (
    '40000000-0000-0000-0000-000000000011',
    '10000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    '00000000-0000-0000-0000-000000000011',
    'active',
    'administrator_assignment',
    true,
    false,
    'active',
    false
);

INSERT INTO public.organization_role_assignments (
    id, organization_id, user_id, role_code, assignment_status, assignment_source, grant_reason
)
VALUES (
    '50000000-0000-0000-0000-000000000011',
    '10000000-0000-0000-0000-000000000001',
    '00000000-0000-0000-0000-000000000011',
    'administrator',
    'active',
    'administrator_assignment',
    'P3.1-F delegated branch invitation test'
);

INSERT INTO public.branch_role_assignments (
    id, organization_id, church_id, user_id, role_code, assignment_status, assignment_source, grant_reason
)
VALUES (
    '60000000-0000-0000-0000-000000000011',
    '10000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    '00000000-0000-0000-0000-000000000011',
    'branch_admin',
    'active',
    'administrator_assignment',
    'P3.1-F delegated East invitation test'
);

INSERT INTO auth.users (id, email, email_confirmed_at, confirmed_at)
VALUES
(
    '00000000-0000-0000-0000-000000000012',
    'invitee@example.test',
    NULL,
    NULL
),
(
    '00000000-0000-0000-0000-000000000011',
    'invite-admin@example.test',
    pg_catalog.statement_timestamp(),
    pg_catalog.statement_timestamp()
);

CREATE TEMP TABLE p31f_test_invitations (
    invitation_key text PRIMARY KEY,
    invitation_id uuid NOT NULL,
    invitation_token uuid NOT NULL
);
GRANT SELECT, INSERT ON TABLE p31f_test_invitations TO authenticated, service_role;

SET ROLE authenticated;

-- Owner creates an organization-only and a branch-scoped invitation for the
-- same email. Different scopes are independent; duplicate pending invitations
-- within one scope are rejected.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $p31f_owner_create$
DECLARE
    v_org jsonb;
    v_branch jsonb;
    v_duplicate_failed boolean := false;
    v_list jsonb;
BEGIN
    v_org := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'invitee@example.test',
        NULL,
        168
    );
    IF v_org->>'status' <> 'created'
       OR v_org->>'scope' <> 'organization'
       OR v_org->>'invitation_token' IS NULL THEN
        RAISE EXCEPTION 'P3.1-F: Owner could not create an organization invitation.';
    END IF;

    INSERT INTO p31f_test_invitations VALUES (
        'organization_main',
        (v_org->>'invitation_id')::uuid,
        (v_org->>'invitation_token')::uuid
    );

    BEGIN
        PERFORM public.create_my_organization_member_invitation(
            '10000000-0000-0000-0000-000000000001',
            'invitee@example.test',
            NULL,
            168
        );
        RAISE EXCEPTION 'P3.1-F: duplicate pending organization invitation unexpectedly succeeded.';
    EXCEPTION WHEN unique_violation THEN
        v_duplicate_failed := true;
    END;

    IF NOT v_duplicate_failed THEN
        RAISE EXCEPTION 'P3.1-F: duplicate organization invitation was not rejected.';
    END IF;

    v_branch := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'invitee@example.test',
        '20000000-0000-0000-0000-000000000002',
        168
    );
    IF v_branch->>'status' <> 'created'
       OR v_branch->>'scope' <> 'branch'
       OR v_branch->>'invitation_token' IS NULL THEN
        RAISE EXCEPTION 'P3.1-F: Owner could not create an East branch invitation.';
    END IF;

    INSERT INTO p31f_test_invitations VALUES (
        'branch_main',
        (v_branch->>'invitation_id')::uuid,
        (v_branch->>'invitation_token')::uuid
    );

    v_branch := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'revokee@example.test',
        '20000000-0000-0000-0000-000000000002',
        168
    );
    INSERT INTO p31f_test_invitations VALUES (
        'branch_admin_revoke',
        (v_branch->>'invitation_id')::uuid,
        (v_branch->>'invitation_token')::uuid
    );

    v_org := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'revokee@example.test',
        NULL,
        168
    );
    INSERT INTO p31f_test_invitations VALUES (
        'organization_revoke',
        (v_org->>'invitation_id')::uuid,
        (v_org->>'invitation_token')::uuid
    );

    v_org := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'expiree@example.test',
        NULL,
        168
    );
    INSERT INTO p31f_test_invitations VALUES (
        'organization_expire',
        (v_org->>'invitation_id')::uuid,
        (v_org->>'invitation_token')::uuid
    );

    v_org := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'different@example.test',
        NULL,
        168
    );
    INSERT INTO p31f_test_invitations VALUES (
        'organization_email_mismatch',
        (v_org->>'invitation_id')::uuid,
        (v_org->>'invitation_token')::uuid
    );

    v_list := public.list_my_organization_member_invitations(
        '10000000-0000-0000-0000-000000000001',
        50
    );
    IF jsonb_array_length(v_list) <> 6
       OR v_list::text LIKE '%invitation_token%' THEN
        RAISE EXCEPTION 'P3.1-F: Owner invitation listing omitted records or exposed a token.';
    END IF;
END;
$p31f_owner_create$;

-- A delegated Organization Administrator may invite to the exact branch where
-- they have Branch Admin. They may not invite organization-wide or to another branch.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000011', false);
DO $p31f_admin_scope$
DECLARE
    v_result jsonb;
    v_list jsonb;
    v_id uuid;
    v_revoke jsonb;
    v_org_invite_denied boolean := false;
    v_wrong_branch_denied boolean := false;
BEGIN
    v_result := public.create_my_organization_member_invitation(
        '10000000-0000-0000-0000-000000000001',
        'admin-invite@example.test',
        '20000000-0000-0000-0000-000000000002',
        72
    );
    IF v_result->>'status' <> 'created' OR v_result->>'scope' <> 'branch' THEN
        RAISE EXCEPTION 'P3.1-F: delegated Administrator could not invite to the authorized branch.';
    END IF;
    v_id := (v_result->>'invitation_id')::uuid;
    INSERT INTO p31f_test_invitations VALUES (
        'admin_branch_invitation', v_id, (v_result->>'invitation_token')::uuid
    );

    BEGIN
        PERFORM public.create_my_organization_member_invitation(
            '10000000-0000-0000-0000-000000000001',
            'admin-org-invite@example.test',
            NULL,
            72
        );
        RAISE EXCEPTION 'P3.1-F: Administrator unexpectedly created an organization-wide invitation.';
    EXCEPTION WHEN insufficient_privilege THEN
        v_org_invite_denied := true;
    END;

    BEGIN
        PERFORM public.create_my_organization_member_invitation(
            '10000000-0000-0000-0000-000000000001',
            'admin-other-branch@example.test',
            '20000000-0000-0000-0000-000000000001',
            72
        );
        RAISE EXCEPTION 'P3.1-F: Administrator unexpectedly invited a member to a non-delegated branch.';
    EXCEPTION WHEN insufficient_privilege THEN
        v_wrong_branch_denied := true;
    END;

    IF NOT v_org_invite_denied OR NOT v_wrong_branch_denied THEN
        RAISE EXCEPTION 'P3.1-F: delegated Administrator scope restrictions were not enforced.';
    END IF;

    v_list := public.list_my_organization_member_invitations(
        '10000000-0000-0000-0000-000000000001',
        50
    );
    IF jsonb_array_length(v_list) <> 3
       OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_list) AS item
            WHERE item->>'scope' <> 'branch'
               OR item->>'church_id' <> '20000000-0000-0000-0000-000000000002'
       )
       OR v_list::text LIKE '%invitation_token%' THEN
        RAISE EXCEPTION 'P3.1-F: Administrator invitation list crossed branch scope or exposed a token.';
    END IF;

    v_revoke := public.revoke_my_organization_member_invitation(
        v_id,
        'The selected branch invite is no longer required.'
    );
    IF v_revoke->>'status' <> 'success' THEN
        RAISE EXCEPTION 'P3.1-F: delegated Administrator could not revoke their branch invitation.';
    END IF;
END;
$p31f_admin_scope$;

-- A Branch Admin without an Organization Administrator assignment cannot issue
-- or inspect P3.1-F invitations through the governance invitation RPCs.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000005', false);
DO $p31f_branch_admin_only_denied$
BEGIN
    BEGIN
        PERFORM public.create_my_organization_member_invitation(
            '10000000-0000-0000-0000-000000000001',
            'branch-only@example.test',
            '20000000-0000-0000-0000-000000000001',
            72
        );
        RAISE EXCEPTION 'P3.1-F: Branch Admin without organization Admin role unexpectedly created an invitation.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.list_my_organization_member_invitations(
            '10000000-0000-0000-0000-000000000001',
            50
        );
        RAISE EXCEPTION 'P3.1-F: Branch Admin without organization Admin role unexpectedly listed invitations.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$p31f_branch_admin_only_denied$;

-- The signup Edge Function's service-role preflight validates token/email but
-- does not disclose token metadata to authenticated browser clients.
RESET ROLE;
SET ROLE service_role;
DO $p31f_signup_preflight$
DECLARE
    v_valid_token uuid;
BEGIN
    SELECT invitation_token INTO v_valid_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_main';

    IF public.check_organization_member_invitation_signup(
        v_valid_token,
        'invitee@example.test'
    ) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'P3.1-F: service-role signup preflight rejected a valid invitation.';
    END IF;

    IF public.check_organization_member_invitation_signup(
        v_valid_token,
        'someone-else@example.test'
    ) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'P3.1-F: service-role signup preflight accepted the wrong email.';
    END IF;
END;
$p31f_signup_preflight$;

RESET ROLE;

-- The target must verify their Supabase Auth email before consuming a token.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000012', false);
SET ROLE authenticated;
DO $p31f_unverified_email_denied$
DECLARE
    v_token uuid;
BEGIN
    SELECT invitation_token INTO v_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_main';

    BEGIN
        PERFORM public.accept_my_organization_member_invitation(v_token);
        RAISE EXCEPTION 'P3.1-F: unverified email unexpectedly accepted an invitation.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$p31f_unverified_email_denied$;

RESET ROLE;
UPDATE auth.users
   SET email_confirmed_at = pg_catalog.statement_timestamp(),
       confirmed_at = pg_catalog.statement_timestamp()
 WHERE id = '00000000-0000-0000-0000-000000000012';

-- Force this fixture invitation into its expired state deterministically.
UPDATE private.organization_member_invitations
   SET expires_at = pg_catalog.statement_timestamp() - interval '1 minute'
 WHERE id = (
    SELECT invitation_id FROM p31f_test_invitations
     WHERE invitation_key = 'organization_expire'
 );

SET ROLE authenticated;
DO $p31f_accept_org_and_branch$
DECLARE
    v_org_token uuid;
    v_branch_token uuid;
    v_result jsonb;
BEGIN
    SELECT invitation_token INTO v_org_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_main';
    SELECT invitation_token INTO v_branch_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'branch_main';

    v_result := public.accept_my_organization_member_invitation(v_org_token);
    IF v_result->>'status' <> 'success'
       OR v_result->>'scope' <> 'organization'
       OR v_result->>'organization_membership_created' <> 'true'
       OR v_result->>'branch_membership_created' <> 'false' THEN
        RAISE EXCEPTION 'P3.1-F: organization-only invitation did not create only organization membership.';
    END IF;

    -- Retrying the same token is safe but cannot create a second membership.
    v_result := public.accept_my_organization_member_invitation(v_org_token);
    IF v_result->>'status' <> 'already_accepted' THEN
        RAISE EXCEPTION 'P3.1-F: repeated organization invitation acceptance was not idempotent.';
    END IF;

    v_result := public.accept_my_organization_member_invitation(v_branch_token);
    IF v_result->>'status' <> 'success'
       OR v_result->>'scope' <> 'branch'
       OR v_result->>'organization_membership_created' <> 'false'
       OR v_result->>'branch_membership_created' <> 'true' THEN
        RAISE EXCEPTION 'P3.1-F: branch invitation did not create exactly the invited branch membership.';
    END IF;

    v_result := public.accept_my_organization_member_invitation(v_branch_token);
    IF v_result->>'status' <> 'already_accepted' THEN
        RAISE EXCEPTION 'P3.1-F: repeated branch invitation acceptance was not idempotent.';
    END IF;
END;
$p31f_accept_org_and_branch$;

DO $p31f_rejected_invites$
DECLARE
    v_result jsonb;
    v_expire_token uuid;
    v_mismatch_token uuid;
    v_revoked_token uuid;
    v_revoked_id uuid;
BEGIN
    SELECT invitation_token INTO v_expire_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_expire';
    v_result := public.accept_my_organization_member_invitation(v_expire_token);
    IF v_result->>'status' <> 'expired' THEN
        RAISE EXCEPTION 'P3.1-F: expired invitation was not rejected with an expired result.';
    END IF;

    -- Change actor context inside the disposable authenticated fixture to
    -- exercise the Owner-only revoke RPC before attempting token acceptance.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
    SELECT invitation_id, invitation_token
      INTO v_revoked_id, v_revoked_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_revoke';
    PERFORM public.revoke_my_organization_member_invitation(
        v_revoked_id,
        'The organization no longer needs this pending invitation.'
    );
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000012', false);

    SELECT invitation_token INTO v_mismatch_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_email_mismatch';
    BEGIN
        PERFORM public.accept_my_organization_member_invitation(v_mismatch_token);
        RAISE EXCEPTION 'P3.1-F: invitation for a different email was unexpectedly accepted.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    SELECT invitation_token INTO v_revoked_token
      FROM p31f_test_invitations
     WHERE invitation_key = 'organization_revoke';
    BEGIN
        PERFORM public.accept_my_organization_member_invitation(v_revoked_token);
        RAISE EXCEPTION 'P3.1-F: revoked invitation was unexpectedly accepted.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;
END;
$p31f_rejected_invites$;

-- Owners can revoke organization-wide invitations; a branch-scoped Admin
-- cannot revoke or enumerate organization-wide invitations.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
DO $p31f_owner_revoke$
DECLARE
    v_directory jsonb;
    v_invitee jsonb;
    v_history jsonb;
BEGIN
    v_directory := public.get_my_organization_governance_directory(
        '10000000-0000-0000-0000-000000000001'
    );

    SELECT member INTO v_invitee
      FROM jsonb_array_elements(v_directory->'members') AS member
     WHERE member->>'user_id' = '00000000-0000-0000-0000-000000000012';

    IF v_invitee IS NULL
       OR jsonb_array_length(v_invitee->'organization_roles') <> 0
       OR jsonb_array_length(v_invitee->'branch_memberships') <> 1
       OR v_invitee #>> '{branch_memberships,0,church_id}' <> '20000000-0000-0000-0000-000000000002'
       OR jsonb_array_length(v_invitee #> '{branch_memberships,0,roles}') <> 0 THEN
        RAISE EXCEPTION 'P3.1-F: accepted invites granted an unexpected branch or organization role.';
    END IF;

    v_history := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 100
    );
    IF NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(v_history->'items') AS item
         WHERE item->>'action' = 'organization_invitation_accepted'
    ) OR NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(v_history->'items') AS item
         WHERE item->>'action' = 'branch_invitation_accepted'
    ) OR NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(v_history->'items') AS item
         WHERE item->>'action' = 'organization_invitation_revoked'
    ) THEN
        RAISE EXCEPTION 'P3.1-F: invitation lifecycle audit events are missing from governance history.';
    END IF;
END;
$p31f_owner_revoke$;

-- Auditor sees invitation events but never their free-text revocation reason.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
DO $p31f_auditor_redaction$
DECLARE
    v_history jsonb;
BEGIN
    v_history := public.get_my_organization_governance_audit(
        '10000000-0000-0000-0000-000000000001', NULL, NULL, 100
    );
    IF v_history->>'can_view_reasons' <> 'false'
       OR EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_history->'items') AS item
             WHERE item->>'reason' IS NOT NULL
       )
       OR NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_history->'items') AS item
             WHERE item->>'action' = 'branch_invitation_revoked'
       ) THEN
        RAISE EXCEPTION 'P3.1-F: Auditor history leaked an invitation reason or omitted branch invitation audit.';
    END IF;
END;
$p31f_auditor_redaction$;

RESET ROLE;

DO $p31f_privileged_final_assertions$
DECLARE
    v_org_membership_count integer;
    v_branch_membership_count integer;
    v_branch_role_count integer;
    v_org_role_count integer;
    v_org_source text;
    v_branch_source text;
    v_billable boolean;
BEGIN
    SELECT count(*)::integer INTO v_org_membership_count
      FROM public.organization_memberships
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000012'
       AND membership_status = 'active';

    SELECT membership_source INTO v_org_source
      FROM public.organization_memberships
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000012';

    SELECT count(*)::integer INTO v_branch_membership_count
      FROM public.branch_memberships
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000012'
       AND membership_status = 'active'
       AND is_approved IS TRUE;

    SELECT membership_source, is_billable_member
      INTO v_branch_source, v_billable
      FROM public.branch_memberships
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND church_id = '20000000-0000-0000-0000-000000000002'
       AND user_id = '00000000-0000-0000-0000-000000000012';

    SELECT count(*)::integer INTO v_org_role_count
      FROM public.organization_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000012';

    SELECT count(*)::integer INTO v_branch_role_count
      FROM public.branch_role_assignments
     WHERE organization_id = '10000000-0000-0000-0000-000000000001'
       AND user_id = '00000000-0000-0000-0000-000000000012';

    IF v_org_membership_count <> 1
       OR v_org_source <> 'organization_invitation'
       OR v_branch_membership_count <> 1
       OR v_branch_source <> 'branch_invitation'
       OR v_billable IS DISTINCT FROM true
       OR v_org_role_count <> 0
       OR v_branch_role_count <> 0 THEN
        RAISE EXCEPTION 'P3.1-F: invitation acceptance did not persist the expected membership-only state.';
    END IF;
END;
$p31f_privileged_final_assertions$;

SELECT 'P3.1-A/B/C/D/E/F organization governance tests passed.' AS result;
