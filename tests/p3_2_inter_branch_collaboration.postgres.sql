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
    name text NOT NULL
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

CREATE TABLE private.organization_audit_log (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    organization_id uuid NOT NULL,
    branch_church_id uuid,
    actor_user_id uuid,
    target_user_id uuid,
    action text NOT NULL,
    details jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);
ALTER TABLE private.organization_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.organization_audit_log FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.church_organizations (id, name, status) VALUES
('10000000-0000-0000-0000-000000000001', 'Network One', 'active'),
('20000000-0000-0000-0000-000000000001', 'Network Two', 'active');

INSERT INTO public.churches (id, name) VALUES
('10000000-0000-0000-0000-000000000101', 'North Branch'),
('10000000-0000-0000-0000-000000000102', 'East Branch'),
('10000000-0000-0000-0000-000000000103', 'West Branch'),
('20000000-0000-0000-0000-000000000104', 'Other Network Branch');

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_status) VALUES
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', 'approved'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000102', 'approved'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000103', 'approved'),
('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000104', 'approved');

INSERT INTO public.profiles (id, status, is_blocked, email, display_name) VALUES
('10000000-0000-0000-0000-000000000001', 'active', false, 'owner@example.test', 'Network Owner'),
('10000000-0000-0000-0000-000000000002', 'active', false, 'admin@example.test', 'Network Administrator'),
('10000000-0000-0000-0000-000000000003', 'active', false, 'north@example.test', 'North Branch Admin'),
('10000000-0000-0000-0000-000000000004', 'active', false, 'east@example.test', 'East Branch Pastor'),
('10000000-0000-0000-0000-000000000005', 'active', false, 'west@example.test', 'West Branch Deacon'),
('10000000-0000-0000-0000-000000000006', 'active', false, 'member@example.test', 'Ordinary Member'),
('20000000-0000-0000-0000-000000000007', 'active', false, 'other@example.test', 'Other Network Admin'),
('10000000-0000-0000-0000-000000000008', 'active', true, 'blocked@example.test', 'Blocked User');

INSERT INTO public.organization_memberships (
    organization_id, user_id, membership_status,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT '10000000-0000-0000-0000-000000000001', user_id, 'active', 'active', false
FROM (VALUES
    ('10000000-0000-0000-0000-000000000001'::uuid),
    ('10000000-0000-0000-0000-000000000002'::uuid),
    ('10000000-0000-0000-0000-000000000003'::uuid),
    ('10000000-0000-0000-0000-000000000004'::uuid),
    ('10000000-0000-0000-0000-000000000005'::uuid),
    ('10000000-0000-0000-0000-000000000006'::uuid),
    ('10000000-0000-0000-0000-000000000008'::uuid)
) AS members(user_id);

INSERT INTO public.organization_memberships (
    organization_id, user_id, membership_status,
    profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES (
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000007',
    'active', 'active', false
);

INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status,
    is_approved, profile_status_snapshot, profile_is_blocked_snapshot
)
VALUES
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000002', 'active', true, 'active', false),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000003', 'active', true, 'active', false),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000102', '10000000-0000-0000-0000-000000000004', 'active', true, 'active', false),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000103', '10000000-0000-0000-0000-000000000005', 'active', true, 'active', false),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000102', '10000000-0000-0000-0000-000000000006', 'active', true, 'active', false),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000008', 'active', true, 'active', true),
('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000104', '20000000-0000-0000-0000-000000000007', 'active', true, 'active', false);

INSERT INTO public.organization_role_assignments (
    organization_id, user_id, role_code, assignment_status
)
VALUES
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'owner', 'active'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'administrator', 'active'),
('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000007', 'owner', 'active');

INSERT INTO public.branch_role_assignments (
    organization_id, church_id, user_id, role_code, assignment_status
)
VALUES
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000002', 'branch_admin', 'active'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000003', 'branch_admin', 'active'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000101', '10000000-0000-0000-0000-000000000008', 'branch_admin', 'active'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000102', '10000000-0000-0000-0000-000000000004', 'pastor', 'active'),
('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000103', '10000000-0000-0000-0000-000000000005', 'deacon', 'active'),
('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000104', '20000000-0000-0000-0000-000000000007', 'branch_admin', 'active');

\ir ../supabase/migrations/20261230200000_p32_inter_branch_collaborations.sql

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
    NOT pg_catalog.has_table_privilege('authenticated', 'private.organization_branch_collaborations', 'SELECT')
    AND NOT pg_catalog.has_table_privilege('service_role', 'private.organization_branch_collaborations', 'SELECT')
    AND NOT pg_catalog.has_table_privilege('authenticated', 'private.organization_branch_collaboration_participants', 'SELECT'),
    'collaboration tables must not be directly readable by browser or service roles'
);

SELECT pg_temp.assert_true(
    NOT pg_catalog.has_function_privilege('authenticated', 'private.can_manage_branch_collaboration(uuid,uuid)', 'EXECUTE')
    AND NOT pg_catalog.has_function_privilege('authenticated', 'private.can_respond_to_branch_collaboration(uuid,uuid)', 'EXECUTE'),
    'private authorization helpers must not be directly executable'
);

SELECT pg_temp.assert_true(
    (SELECT relrowsecurity AND relforcerowsecurity
       FROM pg_catalog.pg_class
      WHERE oid = 'private.organization_branch_collaborations'::regclass)
    AND
    (SELECT relrowsecurity AND relforcerowsecurity
       FROM pg_catalog.pg_class
      WHERE oid = 'private.organization_branch_collaboration_participants'::regclass),
    'both private collaboration tables must have forced RLS'
);

-- An Administrator can only act in a branch where they have explicit Branch Admin delegation.
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000002',
    $sql$SELECT public.create_my_branch_collaboration(
        '10000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000102',
        'Unauthorized host branch',
        'This attempt must be rejected because the Administrator has no Branch Admin delegation here.',
        'outreach',
        ARRAY['10000000-0000-0000-0000-000000000101'::uuid]
    )$sql$
);

-- The collaboration options RPC returns only organizations with manageable
-- branches and marks exactly which branch the current actor can host from.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT pg_temp.assert_true(
    (public.list_my_branch_collaboration_options()->0->>'organization_id')
        = '10000000-0000-0000-0000-000000000001',
    'delegated Administrator sees only the organization where they can manage a branch'
);

-- The second organization has one approved branch and an eligible Owner.
-- It must not receive a collaboration workspace with no possible partner.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '20000000-0000-0000-0000-000000000007', false);
SELECT pg_temp.assert_true(
    public.list_my_branch_collaboration_options() = '[]'::jsonb,
    'single-branch Owner receives no inter-branch collaboration navigation'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT pg_temp.assert_true(
    (
        SELECT
            pg_catalog.bool_or(
                branch_entry.value->>'branch_name' = 'North Branch'
                AND (branch_entry.value->>'can_host')::boolean
                AND (branch_entry.value->>'can_respond')::boolean
            )
            AND pg_catalog.bool_or(
                branch_entry.value->>'branch_name' = 'East Branch'
                AND NOT (branch_entry.value->>'can_host')::boolean
                AND NOT (branch_entry.value->>'can_respond')::boolean
            )
        FROM pg_catalog.jsonb_array_elements(
            public.list_my_branch_collaboration_options()->0->'branches'
        ) AS branch_entry(value)
    ),
    'collaboration options distinguish host-eligible branches from other branches'
);

-- Organization Owner can oversee all approved branches but does not receive
-- branch-response authority without explicit branch membership and a branch role.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
SELECT pg_temp.assert_true(
    (
        SELECT
            pg_catalog.bool_and((branch_entry.value->>'can_host')::boolean)
            AND pg_catalog.bool_and(NOT (branch_entry.value->>'can_respond')::boolean)
        FROM pg_catalog.jsonb_array_elements(
            public.list_my_branch_collaboration_options()->0->'branches'
        ) AS branch_entry(value)
    ),
    'Organization Owner oversight does not imply partner branch response authority'
);

-- Branch A administrator creates a joint initiative for Branches B and C.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT (public.create_my_branch_collaboration(
    '10000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000101',
    'Joint Community Outreach',
    'Coordinate a shared community outreach programme across three network branches.',
    'outreach',
    ARRAY[
        '10000000-0000-0000-0000-000000000102'::uuid,
        '10000000-0000-0000-0000-000000000103'::uuid
    ],
    '2027-01-10 07:00:00+03',
    '2027-01-10 15:00:00+03'
)->>'collaboration_id') AS collaboration_id \gset first_

SELECT pg_temp.assert_true(
    (public.list_my_branch_collaborations('10000000-0000-0000-0000-000000000001')->0->>'collaboration_id') = :'first_collaboration_id',
    'host Branch Admin can see the collaboration'
);

-- An invited branch member without a leadership role cannot respond.
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000006',
    format(
        'SELECT public.respond_to_my_branch_collaboration(%L::uuid, %L::uuid, %L)',
        :'first_collaboration_id',
        '10000000-0000-0000-0000-000000000102',
        'accept'
    )
);

-- An Organization Owner has organization-wide visibility, but cannot accept on behalf of Branch B.
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000001',
    format(
        'SELECT public.respond_to_my_branch_collaboration(%L::uuid, %L::uuid, %L)',
        :'first_collaboration_id',
        '10000000-0000-0000-0000-000000000102',
        'accept'
    )
);

-- A leader of the invited branch can accept, activating the collaboration.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
SELECT pg_temp.assert_true(
    (public.respond_to_my_branch_collaboration(
        :'first_collaboration_id',
        '10000000-0000-0000-0000-000000000102',
        'accept'
    )->>'collaboration_status') = 'active',
    'invited branch Pastor can accept and activate the collaboration'
);

-- Another invited branch may decline after the collaboration is active.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', false);
SELECT pg_temp.assert_true(
    (public.respond_to_my_branch_collaboration(
        :'first_collaboration_id',
        '10000000-0000-0000-0000-000000000103',
        'decline',
        'This branch cannot support the proposed date due to its existing ministry schedule.'
    )->>'collaboration_status') = 'active',
    'one accepted partner keeps the overall collaboration active'
);

-- A Branch Admin from a participant branch can see the limited collaboration summary.
SELECT pg_temp.assert_true(
    (public.list_my_branch_collaborations('10000000-0000-0000-0000-000000000001')->0->>'title') = 'Joint Community Outreach',
    'invited branch leader can see metadata for the shared collaboration'
);

-- Ordinary member and an unrelated organization cannot read the collaboration.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', false);
SELECT pg_temp.assert_true(
    public.list_my_branch_collaborations('10000000-0000-0000-0000-000000000001') = '[]'::jsonb,
    'ordinary member receives no collaboration records'
);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
SELECT pg_temp.assert_true(
    public.list_my_branch_collaborations('20000000-0000-0000-0000-000000000001') = '[]'::jsonb,
    'branch leader cannot enumerate a different organization'
);

-- Host Branch Admin closes the accepted collaboration with a recorded reason.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT pg_temp.assert_true(
    (public.finish_my_branch_collaboration(
        :'first_collaboration_id',
        'complete',
        'The joint outreach programme was delivered and the partner branches confirmed completion.'
    )->>'status') = 'completed',
    'host branch can complete an active collaboration'
);

-- All partners declining moves a still-pending proposal to declined.
SELECT (public.create_my_branch_collaboration(
    '10000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000101',
    'Joint Ministry Training',
    'Invite partner branches to coordinate a shared ministry training programme.',
    'training',
    ARRAY[
        '10000000-0000-0000-0000-000000000102'::uuid,
        '10000000-0000-0000-0000-000000000103'::uuid
    ]
)->>'collaboration_id') AS collaboration_id \gset declined_

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
SELECT public.respond_to_my_branch_collaboration(
    :'declined_collaboration_id',
    '10000000-0000-0000-0000-000000000102',
    'decline',
    'This branch cannot participate during the proposed training period.'
);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', false);
SELECT pg_temp.assert_true(
    (public.respond_to_my_branch_collaboration(
        :'declined_collaboration_id',
        '10000000-0000-0000-0000-000000000103',
        'decline',
        'This branch has a conflicting training schedule during the proposed period.'
    )->>'collaboration_status') = 'declined',
    'all partner branches declining closes the proposal as declined'
);

-- Host can cancel a proposal that has not yet been accepted; pending invitations are withdrawn.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
SELECT (public.create_my_branch_collaboration(
    '10000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000101',
    'Shared Worship Service',
    'Propose a shared worship service and programme with the East Branch.',
    'joint_worship',
    ARRAY['10000000-0000-0000-0000-000000000102'::uuid]
)->>'collaboration_id') AS collaboration_id \gset cancelled_

SELECT pg_temp.assert_true(
    (public.finish_my_branch_collaboration(
        :'cancelled_collaboration_id',
        'cancel',
        'The host branch rescheduled its annual programme and is withdrawing this proposal.'
    )->>'status') = 'cancelled',
    'host can cancel a pending collaboration'
);

SELECT pg_temp.assert_true(
    (SELECT response_status = 'withdrawn'
       FROM private.organization_branch_collaboration_participants
      WHERE collaboration_id = :'cancelled_collaboration_id'
        AND participant_role = 'partner'),
    'cancelling a proposal withdraws its pending partner invitations'
);

-- Organization Owner may create a proposal for an approved branch without
-- silently gaining branch membership; invited branch leaders still respond.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
SELECT (public.create_my_branch_collaboration(
    '10000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000103',
    'Network Resource Sharing',
    'Coordinate a voluntary sharing schedule for common ministry equipment.',
    'resource_sharing',
    ARRAY['10000000-0000-0000-0000-000000000101'::uuid]
)->>'collaboration_id') AS collaboration_id \gset owner_created_

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
          FROM private.organization_branch_collaborations
         WHERE id = :'owner_created_collaboration_id'
           AND created_by = '10000000-0000-0000-0000-000000000001'
    ),
    'Organization Owner can originate a collaboration without creating branch membership'
);

-- Cross-organization partner IDs, blocked actors and arbitrary target branches fail closed.
SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000002',
    $sql$SELECT public.create_my_branch_collaboration(
        '10000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000101',
        'Cross organization attempt',
        'This proposal tries to invite a branch from a different organization.',
        'outreach',
        ARRAY['20000000-0000-0000-0000-000000000104'::uuid]
    )$sql$
);

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000008', false);
SELECT pg_temp.assert_true(
    public.list_my_branch_collaboration_options() = '[]'::jsonb,
    'blocked user receives no collaboration workspace options'
);

SELECT pg_temp.expect_denied(
    '10000000-0000-0000-0000-000000000008',
    $sql$SELECT public.create_my_branch_collaboration(
        '10000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000101',
        'Blocked actor attempt',
        'A blocked account must not be able to create a branch collaboration.',
        'outreach',
        ARRAY['10000000-0000-0000-0000-000000000102'::uuid]
    )$sql$
);

SELECT pg_temp.assert_true(
    (SELECT pg_catalog.count(*) FROM private.organization_audit_log
      WHERE action LIKE 'branch_collaboration_%') >= 8,
    'collaboration create, response and closure actions are audited'
);

SELECT 'P3.2 PostgreSQL 17 collaboration acceptance passed' AS result;
