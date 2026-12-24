-- Integration contract for 20261224090000_church_dashboard_member_roster_rpc.sql.
-- Runs only against a disposable PostgreSQL 17 service in GitHub Actions.

\set ON_ERROR_STOP on

BEGIN;

INSERT INTO public.churches (id, status) VALUES
    ('10000000-0000-4000-8000-000000000001', 'approved'),
    ('10000000-0000-4000-8000-000000000002', 'approved'),
    ('10000000-0000-4000-8000-000000000003', 'pending');

INSERT INTO public.profiles (id, role, church_id, status, is_blocked, full_name) VALUES
    -- Authorized Church Admin and visible active member in church 1.
    ('20000000-0000-4000-8000-000000000001', 'church_admin', '10000000-0000-4000-8000-000000000001', 'active', false, 'Church One Admin'),
    ('20000000-0000-4000-8000-000000000002', 'member', '10000000-0000-4000-8000-000000000001', 'active', false, 'Church One Member'),
    -- These church 1 profiles must not be exposed by the roster.
    ('20000000-0000-4000-8000-000000000003', 'member', '10000000-0000-4000-8000-000000000001', 'pending', false, 'Pending Member'),
    ('20000000-0000-4000-8000-000000000004', 'member', '10000000-0000-4000-8000-000000000001', 'active', true, 'Blocked Member'),
    ('20000000-0000-4000-8000-000000000005', 'member', '10000000-0000-4000-8000-000000000001', 'active', NULL, 'Ambiguous Block State'),
    ('20000000-0000-4000-8000-000000000006', 'super_admin', '10000000-0000-4000-8000-000000000001', 'active', false, 'Platform Super Admin'),
    ('20000000-0000-4000-8000-000000000007', 'member', '10000000-0000-4000-8000-000000000001', 'active', false, 'Allowlisted Platform User'),
    -- Other churches and unauthorized caller roles.
    ('20000000-0000-4000-8000-000000000008', 'member', '10000000-0000-4000-8000-000000000002', 'active', false, 'Church Two Member'),
    ('20000000-0000-4000-8000-000000000009', 'finance', '10000000-0000-4000-8000-000000000001', 'active', false, 'Finance User'),
    ('20000000-0000-4000-8000-000000000010', 'church_admin', '10000000-0000-4000-8000-000000000001', 'pending', false, 'Pending Admin'),
    ('20000000-0000-4000-8000-000000000011', 'church_admin', '10000000-0000-4000-8000-000000000001', 'active', true, 'Blocked Admin'),
    ('20000000-0000-4000-8000-000000000012', 'church_admin', '10000000-0000-4000-8000-000000000003', 'active', false, 'Admin Of Pending Church');

INSERT INTO private.platform_admins (user_id)
VALUES ('20000000-0000-4000-8000-000000000007');

DO $privilege_contract$
BEGIN
    IF pg_catalog.has_function_privilege(
           'authenticated',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS NOT TRUE THEN
        RAISE EXCEPTION 'Authenticated role must be able to execute the roster RPC.';
    END IF;

    IF pg_catalog.has_function_privilege(
           'anon',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS TRUE THEN
        RAISE EXCEPTION 'Anonymous role must not be able to execute the roster RPC.';
    END IF;

    IF pg_catalog.has_function_privilege(
           'service_role',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS TRUE THEN
        RAISE EXCEPTION 'Service role must not be granted direct execution of the roster RPC.';
    END IF;
END;
$privilege_contract$;

-- Valid Church Admin sees only active, unblocked members from the assigned
-- approved church, and only the three explicitly returned columns.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    true
);

DO $authorized_roster$
DECLARE
    v_ids uuid[];
    v_count integer;
BEGIN
    SELECT
        pg_catalog.array_agg(r.profile_id ORDER BY r.profile_id),
        pg_catalog.count(*)
    INTO v_ids, v_count
    FROM public.get_church_members_for_admin() AS r;

    IF v_count <> 3 THEN
        RAISE EXCEPTION 'Expected exactly 3 visible active profiles, got % with IDs %.', v_count, v_ids;
    END IF;

    IF v_ids IS DISTINCT FROM ARRAY[
        '20000000-0000-4000-8000-000000000001'::uuid,
        '20000000-0000-4000-8000-000000000002'::uuid,
        '20000000-0000-4000-8000-000000000009'::uuid
    ] THEN
        RAISE EXCEPTION 'Roster leaked or omitted profiles: %.', v_ids;
    END IF;
END;
$authorized_roster$;

-- Unauthenticated and non-Church-Admin callers must fail closed.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '', true);
DO $anonymous_contract$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_members_for_admin();
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Roster RPC accepted an unauthenticated caller.';
    END IF;
END;
$anonymous_contract$;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000009',
    true
);
DO $finance_contract$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_members_for_admin();
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Roster RPC accepted a Finance user.';
    END IF;
END;
$finance_contract$;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000010',
    true
);
DO $inactive_admin_contract$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_members_for_admin();
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Roster RPC accepted an inactive Church Admin.';
    END IF;
END;
$inactive_admin_contract$;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000011',
    true
);
DO $blocked_admin_contract$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_members_for_admin();
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Roster RPC accepted a blocked Church Admin.';
    END IF;
END;
$blocked_admin_contract$;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000012',
    true
);
DO $unapproved_church_contract$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_members_for_admin();
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Roster RPC accepted a Church Admin attached to an unapproved church.';
    END IF;
END;
$unapproved_church_contract$;

RESET ROLE;
ROLLBACK;
