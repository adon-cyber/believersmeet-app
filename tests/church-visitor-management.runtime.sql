\set ON_ERROR_STOP on

-- Isolated PostgreSQL 17 Supabase-compatible fixture. This does not connect to Staging.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE TABLE private.platform_admins (user_id uuid PRIMARY KEY);
CREATE SCHEMA cron;
CREATE TABLE cron.job (
    jobid bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    jobname text,
    schedule text NOT NULL,
    command text NOT NULL,
    active boolean NOT NULL DEFAULT true,
    username name NOT NULL DEFAULT CURRENT_USER
);
CREATE FUNCTION cron.unschedule(p_job_name text)
RETURNS boolean
LANGUAGE plpgsql
AS $function$
BEGIN
    DELETE FROM cron.job
     WHERE jobname = p_job_name
       AND username = CURRENT_USER::name;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'could not find valid entry for job %', p_job_name;
    END IF;
    RETURN true;
END;
$function$;
CREATE FUNCTION cron.schedule(p_job_name text, p_schedule text, p_command text)
RETURNS bigint
LANGUAGE plpgsql
AS $function$
DECLARE v_job_id bigint;
BEGIN
    INSERT INTO cron.job(jobname, schedule, command)
    VALUES (p_job_name, p_schedule, p_command)
    RETURNING jobid INTO v_job_id;
    RETURN v_job_id;
END;
$function$;


CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text NOT NULL UNIQUE,
    email_confirmed_at timestamptz
);

CREATE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE FUNCTION public.is_platform_admin(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (SELECT 1 FROM private.platform_admins pa WHERE pa.user_id = p_user_id);
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL DEFAULT 'member',
    status text NOT NULL DEFAULT 'active',
    is_blocked boolean NOT NULL DEFAULT false,
    is_verified boolean NOT NULL DEFAULT false,
    full_name text,
    display_name text
);

CREATE TABLE public.events (
    id uuid PRIMARY KEY,
    church_id uuid REFERENCES public.churches(id),
    host_church_id uuid REFERENCES public.churches(id)
);

CREATE TABLE private.church_attendance_sessions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    session_type text NOT NULL,
    group_id uuid,
    status text NOT NULL
);

CREATE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND EXISTS (
           SELECT 1 FROM public.churches c
            WHERE c.id = p_church_id
              AND c.status = 'approved'
       )
       AND p_as_of IS NOT NULL;
$function$;

-- Apply the exact candidate migration.
\i supabase/migrations/20261216190000_church_visitor_management_foundation.sql

-- The migration installs the named daily job and performs an initial retention sweep.
DO $test$
DECLARE
    v_job cron.job%ROWTYPE;
    v_last_run timestamptz;
BEGIN
    SELECT * INTO v_job FROM cron.job
     WHERE jobname = 'believersmeet-church-visitor-retention';
    IF NOT FOUND OR v_job.schedule <> '15 23 * * *'
       OR v_job.command <> 'SELECT public.run_church_visitor_retention();'
       OR v_job.username <> 'postgres' OR v_job.active IS NOT TRUE THEN
        RAISE EXCEPTION 'Visitor retention cron job was not registered as 23:15 GMT under postgres.';
    END IF;

    SELECT last_success_at INTO v_last_run
      FROM private.church_visitor_retention_control
     WHERE singleton_id IS TRUE;
    IF v_last_run IS NULL OR v_last_run < pg_catalog.clock_timestamp() - INTERVAL '5 minutes' THEN
        RAISE EXCEPTION 'The initial visitor retention sweep did not set a fresh heartbeat.';
    END IF;
END;
$test$;

-- Runtime fixtures: two approved churches, two administrators, one worker and one platform admin.
INSERT INTO public.churches (id, name, status) VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Church Alpha', 'approved'),
    ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'Church Beta', 'approved');

INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
    ('11111111-1111-4111-8111-111111111111', 'admin-alpha@example.test', pg_catalog.clock_timestamp()),
    ('22222222-2222-4222-8222-222222222222', 'worker-alpha@example.test', pg_catalog.clock_timestamp()),
    ('33333333-3333-4333-8333-333333333333', 'unassigned-alpha@example.test', pg_catalog.clock_timestamp()),
    ('44444444-4444-4444-8444-444444444444', 'admin-beta@example.test', pg_catalog.clock_timestamp()),
    ('55555555-5555-4555-8555-555555555555', 'platform-admin@example.test', pg_catalog.clock_timestamp()),
    ('66666666-6666-4666-8666-666666666666', 'unverified-alpha@example.test', NULL),
    ('77777777-7777-4777-8777-777777777777', 'allowlisted-admin@example.test', pg_catalog.clock_timestamp());

INSERT INTO private.platform_admins (user_id) VALUES
    ('55555555-5555-4555-8555-555555555555'),
    ('77777777-7777-4777-8777-777777777777');

INSERT INTO public.profiles (id, church_id, role, status, is_blocked, is_verified, full_name) VALUES
    ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'church_admin', 'active', false, true, 'Alpha Admin'),
    ('22222222-2222-4222-8222-222222222222', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'member', 'active', false, true, 'Alpha Worker'),
    ('33333333-3333-4333-8333-333333333333', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'member', 'active', false, true, 'Alpha Member'),
    ('44444444-4444-4444-8444-444444444444', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'church_admin', 'active', false, true, 'Beta Admin'),
    ('55555555-5555-4555-8555-555555555555', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'super_admin', 'active', false, true, 'Platform Admin'),
    ('66666666-6666-4666-8666-666666666666', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'member', 'active', false, false, 'Unverified Member'),
    ('77777777-7777-4777-8777-777777777777', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'church_admin', 'active', false, true, 'Allowlisted Church Admin');

INSERT INTO public.events (id, church_id, host_church_id) VALUES
    ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', NULL),
    ('ffffffff-ffff-4fff-8fff-ffffffffffff', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', NULL);

INSERT INTO private.church_attendance_sessions (id, church_id, session_type, group_id, status)
VALUES (
    '99999999-9999-4999-8999-999999999999',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'church_service',
    NULL,
    'closed'
);

CREATE TEMP TABLE visitor_test_ids (
    id_key text PRIMARY KEY,
    id_value uuid NOT NULL
);
GRANT SELECT, INSERT, UPDATE ON visitor_test_ids TO authenticated, service_role;

-- The tables are private, RLS-enabled and inaccessible directly to API roles.
DO $test$
DECLARE
    v_name text;
BEGIN
    FOREACH v_name IN ARRAY ARRAY[
        'church_visitor_intake_settings',
        'church_visitors',
        'church_visitor_visits',
        'church_visitor_assignments',
        'church_visitor_followup_log',
        'church_visitor_audit_log',
        'church_visitor_intake_rate_limits'
    ] LOOP
        IF NOT (
            SELECT c.relrowsecurity
              FROM pg_catalog.pg_class c
              JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'private' AND c.relname = v_name
        ) THEN
            RAISE EXCEPTION 'RLS is not enabled on private.%', v_name;
        END IF;
    END LOOP;

    IF pg_catalog.has_table_privilege('anon', 'private.church_visitors', 'SELECT')
       OR pg_catalog.has_table_privilege('authenticated', 'private.church_visitors', 'SELECT')
       OR pg_catalog.has_table_privilege('service_role', 'private.church_visitors', 'SELECT') THEN
        RAISE EXCEPTION 'API roles must not have direct visitor-table SELECT';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.submit_church_visitor_intake(uuid,text,text,text,text,text,text,boolean,uuid,text,uuid)', 'EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated', 'public.submit_church_visitor_intake(uuid,text,text,text,text,text,text,boolean,uuid,text,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Public or authenticated browser roles must not execute the service intake RPC';
    END IF;
    IF NOT pg_catalog.has_function_privilege('service_role', 'public.submit_church_visitor_intake(uuid,text,text,text,text,text,text,boolean,uuid,text,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Service role must be able to execute the visitor intake RPC';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.create_church_visitor(text,text,text,text,text,text,boolean,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous visitors must not call the staff-assisted visitor RPC';
    END IF;
    IF NOT pg_catalog.has_function_privilege('authenticated', 'public.create_church_visitor(text,text,text,text,text,text,boolean,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated Church Admin must be able to execute the staff-assisted RPC';
    END IF;

    IF pg_catalog.has_function_privilege('authenticated', 'private.can_manage_church_visitors(uuid)', 'EXECUTE')
       OR pg_catalog.has_function_privilege('anon', 'private.can_access_assigned_church_visitor(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Internal visitor authorization helpers must not be callable directly by browser roles';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.get_church_visitor_linkable_members()', 'EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated', 'public.get_church_visitor_linkable_members()', 'EXECUTE') THEN
        RAISE EXCEPTION 'The verified member picker must be callable only by authenticated Church Admin RPC context';
    END IF;
END;
$test$;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '77777777-7777-4777-8777-777777777777', false);
DO $test$
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_visitors(50, 0);
        RAISE EXCEPTION 'An allowlisted platform administrator with a Church Admin profile was incorrectly granted visitor access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

-- Intake is disabled until a Church Admin explicitly sets consent and retention.
DO $test$
BEGIN
    IF EXISTS (
        SELECT 1 FROM private.church_visitor_intake_settings
         WHERE church_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
           AND intake_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Visitor intake must default to disabled';
    END IF;
END;
$test$;

-- Super Admin cannot use the visitor-specific Church Admin permission helper.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '55555555-5555-4555-8555-555555555555', false);
DO $test$
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_visitors(50, 0);
        RAISE EXCEPTION 'Super Admin was incorrectly granted visitor PII access';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

-- Save the church's approved consent wording and retention period while keeping public intake disabled.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', false);
SELECT public.configure_church_visitor_intake(
    false,
    'welcome-v1',
    'By requesting a church welcome, I agree that Church Alpha may use my chosen contact details to contact me about my visit and ways to connect with this church. This is optional.',
    30
);
RESET ROLE;

-- A stale retention heartbeat blocks opt-in and public intake.
UPDATE private.church_visitor_retention_control
   SET last_success_at = pg_catalog.clock_timestamp() - INTERVAL '48 hours'
 WHERE singleton_id IS TRUE;
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', false);
DO $test$
BEGIN
    BEGIN
        PERFORM public.configure_church_visitor_intake(
            true,
            'welcome-v1',
            'By requesting a church welcome, I agree that Church Alpha may use my chosen contact details to contact me about my visit and ways to connect with this church. This is optional.',
            30
        );
        RAISE EXCEPTION 'Public intake was enabled with a stale retention heartbeat';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

SET ROLE anon;
DO $test$
BEGIN
    IF public.get_public_church_visitor_intake_config(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    ) IS NOT NULL THEN
        RAISE EXCEPTION 'A stale retention heartbeat must hide public visitor intake';
    END IF;
END;
$test$;
RESET ROLE;

SET ROLE service_role;
DO $test$
BEGIN
    BEGIN
        PERFORM public.submit_church_visitor_intake(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Paused Visitor',
            'paused@example.test',
            NULL,
            'email',
            'church_qr',
            'welcome-v1',
            true,
            NULL,
            pg_catalog.repeat('b', 64),
            '11111111-1111-4111-8111-111111111110'
        );
        RAISE EXCEPTION 'Public visitor intake was accepted with a stale retention heartbeat';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

-- The scheduled-job function is owned by postgres; invoke it as the owner to simulate a cron execution.
SELECT public.run_church_visitor_retention();

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', false);
SELECT public.configure_church_visitor_intake(
    true,
    'welcome-v1',
    'By requesting a church welcome, I agree that Church Alpha may use my chosen contact details to contact me about my visit and ways to connect with this church. This is optional.',
    30
);
-- Public visitor form configuration reveals only approved church name and current consent text.
SET ROLE anon;
DO $test$
DECLARE
    v_config jsonb;
BEGIN
    v_config := public.get_public_church_visitor_intake_config(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    );
    IF v_config->>'church_name' IS DISTINCT FROM 'Church Alpha'
       OR v_config->>'consent_version' IS DISTINCT FROM 'welcome-v1'
       OR v_config->>'consent_text' IS NULL
       OR v_config ? 'retention_days' THEN
        RAISE EXCEPTION 'Public visitor config must reveal only approved church name and consent text';
    END IF;

    IF public.get_public_church_visitor_intake_config(
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    ) IS NOT NULL THEN
        RAISE EXCEPTION 'A church without enabled visitor intake must not be exposed as open';
    END IF;
END;
$test$;
RESET ROLE;

DO $test$
DECLARE
    v_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_church_visitor_followup_workers();
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'Church Admin should see active, verified, non-platform-admin same-church workers; got %', v_count;
    END IF;
END;
$test$;
INSERT INTO visitor_test_ids (id_key, id_value)
VALUES (
    'visitor',
    public.create_church_visitor(
        'Grace Visitor',
        'grace@example.test',
        '+256 700 111 222',
        'phone',
        'staff_assisted',
        'welcome-v1',
        true,
        NULL
    )
);
INSERT INTO visitor_test_ids (id_key, id_value)
VALUES (
    'assignment',
    public.assign_church_visitor(
        (SELECT id_value FROM visitor_test_ids WHERE id_key = 'visitor'),
        '22222222-2222-4222-8222-222222222222',
        pg_catalog.clock_timestamp() + INTERVAL '2 days'
    )
);
DO $test$
BEGIN
    BEGIN
        PERFORM public.assign_church_visitor(
            (SELECT id_value FROM visitor_test_ids WHERE id_key = 'visitor'),
            '77777777-7777-4777-8777-777777777777', NULL
        );
        RAISE EXCEPTION 'An allowlisted platform administrator was incorrectly assignable as a visitor follow-up worker';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;
DO $test$
DECLARE
    v_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count FROM public.get_church_visitors(50, 0);
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Church Admin should see its own visitor record; got %', v_count;
    END IF;
END;
$test$;
RESET ROLE;

-- An unassigned worker has no visitor rows and cannot act on another worker's assignment.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', false);
DO $test$
DECLARE
    v_count bigint;
    v_visitor_id uuid;
BEGIN
    SELECT id_value INTO v_visitor_id FROM pg_temp.visitor_test_ids WHERE id_key = 'visitor';
    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_my_assigned_church_visitors(50, 0);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Unassigned worker must not see visitor contact details';
    END IF;

    BEGIN
        PERFORM public.withdraw_church_visitor_consent(v_visitor_id);
        RAISE EXCEPTION 'Unassigned worker was incorrectly allowed to withdraw consent';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.get_church_visitor_linkable_members();
        RAISE EXCEPTION 'An unassigned member was incorrectly allowed to browse the verified member picker';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

-- The assigned worker can see only their record, add follow-up, and record service attendance.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', false);
DO $test$
DECLARE
    v_count bigint;
    v_visit_id uuid;
    v_duplicate_visit_id uuid;
    v_visitor_id uuid;
    v_assignment_id uuid;
BEGIN
    SELECT id_value INTO v_visitor_id FROM pg_temp.visitor_test_ids WHERE id_key = 'visitor';
    SELECT id_value INTO v_assignment_id FROM pg_temp.visitor_test_ids WHERE id_key = 'assignment';
    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_my_assigned_church_visitors(50, 0);
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Assigned worker should see exactly their visitor; got %', v_count;
    END IF;

    PERFORM public.record_my_church_visitor_followup(
        v_assignment_id,
        'contacted',
        NULL,
        'phone',
        'contacted',
        'Welcome call completed'
    );

    v_visit_id := public.record_church_visitor_visit(
        v_visitor_id,
        'service',
        '99999999-9999-4999-8999-999999999999',
        NULL,
        pg_catalog.clock_timestamp()
    );
    v_duplicate_visit_id := public.record_church_visitor_visit(
        v_visitor_id,
        'service',
        '99999999-9999-4999-8999-999999999999',
        NULL,
        pg_catalog.clock_timestamp()
    );

    IF v_visit_id IS NULL OR v_duplicate_visit_id IS DISTINCT FROM v_visit_id THEN
        RAISE EXCEPTION 'Repeated service visit should be idempotent';
    END IF;
END;
$test$;
RESET ROLE;

-- Access is revalidated after assignment: changing a worker's role to super_admin
-- must revoke visitor access even when the profile is not platform-admin allowlisted.
UPDATE public.profiles
   SET role = 'super_admin'
 WHERE id = '22222222-2222-4222-8222-222222222222';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', false);
DO $role_changed_worker$
DECLARE
    v_count bigint;
    v_visitor_id uuid;
    v_assignment_id uuid;
BEGIN
    IF public.is_platform_admin('22222222-2222-4222-8222-222222222222') THEN
        RAISE EXCEPTION 'Role-change fixture must not be platform-admin allowlisted';
    END IF;

    SELECT id_value INTO v_visitor_id FROM pg_temp.visitor_test_ids WHERE id_key = 'visitor';
    SELECT id_value INTO v_assignment_id FROM pg_temp.visitor_test_ids WHERE id_key = 'assignment';

    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_my_assigned_church_visitors(50, 0);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'A profile changed to super_admin retained assigned visitor access';
    END IF;

    BEGIN
        PERFORM public.record_my_church_visitor_followup(
            v_assignment_id, 'contact_attempted', NULL, 'phone', 'attempted_no_answer', NULL
        );
        RAISE EXCEPTION 'A super_admin role retained follow-up write access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM public.withdraw_church_visitor_consent(v_visitor_id);
        RAISE EXCEPTION 'A super_admin role retained visitor consent-withdrawal access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

END;
$role_changed_worker$;
RESET ROLE;

UPDATE public.profiles
   SET role = 'member', is_verified = false
 WHERE id = '22222222-2222-4222-8222-222222222222';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', false);
DO $unverified_worker$
DECLARE
    v_count bigint;
    v_assignment_id uuid;
BEGIN
    SELECT id_value INTO v_assignment_id FROM pg_temp.visitor_test_ids WHERE id_key = 'assignment';

    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_my_assigned_church_visitors(50, 0);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'A worker whose verification was revoked retained assigned visitor access';
    END IF;

    BEGIN
        PERFORM public.record_my_church_visitor_followup(
            v_assignment_id, 'contact_attempted', NULL, 'phone', 'attempted_no_answer', NULL
        );
        RAISE EXCEPTION 'A worker whose verification was revoked retained follow-up write access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

END;
$unverified_worker$;
RESET ROLE;

UPDATE public.profiles
   SET role = 'member', is_verified = true
 WHERE id = '22222222-2222-4222-8222-222222222222';

UPDATE private.church_visitor_assignments
   SET assigned_profile_id = '77777777-7777-4777-8777-777777777777'
 WHERE visitor_id = (SELECT id_value FROM visitor_test_ids WHERE id_key = 'visitor')
   AND status = 'active';
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '77777777-7777-4777-8777-777777777777', false);
DO $test$
DECLARE v_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count FROM public.get_my_assigned_church_visitors(50, 0);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'An allowlisted platform administrator must not see even a manually assigned visitor record';
    END IF;
END;
$test$;
RESET ROLE;

-- A church administrator from Church Beta sees no Church Alpha visitors.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '44444444-4444-4444-8444-444444444444', false);
DO $test$
DECLARE
    v_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count FROM public.get_church_visitors(50, 0);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Church Beta must not see Church Alpha visitor records';
    END IF;
END;
$test$;
RESET ROLE;

-- A cross-church event reference is rejected by the server-side intake RPC.
SET ROLE service_role;
DO $test$
BEGIN
    BEGIN
        PERFORM public.submit_church_visitor_intake(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Wrong Event Visitor',
            'wrong-event@example.test',
            NULL,
            'email',
            'event_referral',
            'welcome-v1',
            true,
            'ffffffff-ffff-4fff-8fff-ffffffffffff',
            pg_catalog.repeat('a', 64),
            '11111111-1111-4111-8111-111111111101'
        );
        RAISE EXCEPTION 'An event from another church was incorrectly accepted';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;

-- Explicit consent and idempotency are required for public intake.
SELECT public.submit_church_visitor_intake(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'QR Visitor',
    'qr-visitor@example.test',
    NULL,
    'email',
    'church_qr',
    'welcome-v1',
    true,
    NULL,
    pg_catalog.repeat('a', 64),
    '11111111-1111-4111-8111-111111111102'
);
SELECT public.submit_church_visitor_intake(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'Changed Retry Payload',
    'changed@example.test',
    NULL,
    'email',
    'church_qr',
    'welcome-v1',
    true,
    NULL,
    pg_catalog.repeat('a', 64),
    '11111111-1111-4111-8111-111111111102'
);
RESET ROLE;

DO $test$
DECLARE
    v_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count
      FROM private.church_visitors
     WHERE intake_idempotency_key = '11111111-1111-4111-8111-111111111102';
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Idempotent retry must not create a duplicate visitor';
    END IF;
END;
$test$;

SET ROLE service_role;
DO $test$
BEGIN
    BEGIN
        PERFORM public.submit_church_visitor_intake(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'No Consent Visitor',
            'no-consent@example.test',
            NULL,
            'email',
            'church_qr',
            'welcome-v1',
            false,
            NULL,
            pg_catalog.repeat('a', 64),
            '11111111-1111-4111-8111-111111111103'
        );
        RAISE EXCEPTION 'An intake without explicit consent was incorrectly accepted';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$test$;

-- Rate limiting: one IP fingerprint may create at most eight new intakes per 15-minute window.
DO $test$
DECLARE
    v_index integer;
BEGIN
    FOR v_index IN 1..7 LOOP
        PERFORM public.submit_church_visitor_intake(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Rate Visitor ' || v_index::text,
            'rate-' || v_index::text || '@example.test',
            NULL,
            'email',
            'church_qr',
            'welcome-v1',
            true,
            NULL,
            pg_catalog.repeat('a', 64),
            pg_catalog.md5('visitor-rate-' || v_index::text)::uuid
        );
    END LOOP;

    BEGIN
        PERFORM public.submit_church_visitor_intake(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Rate Visitor Nine',
            'rate-nine@example.test',
            NULL,
            'email',
            'church_qr',
            'welcome-v1',
            true,
            NULL,
            pg_catalog.repeat('a', 64),
            '11111111-1111-4111-8111-111111111109'
        );
        RAISE EXCEPTION 'Visitor intake IP rate limit was not enforced';
    EXCEPTION
        WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$test$;
RESET ROLE;

-- Wrong church, inactive, unverified, unconfirmed, duplicate or platform-admin accounts cannot be linked.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', false);
INSERT INTO visitor_test_ids (id_key, id_value)
VALUES (
    'link_visitor',
    public.create_church_visitor(
        'Link Candidate',
        'link-candidate@example.test',
        NULL,
        'email',
        'staff_assisted',
        'welcome-v1',
        true,
        NULL
    )
);
DO $test$
DECLARE
    v_link_visitor_id uuid;
    v_duplicate_visitor_id uuid;
    v_count bigint;
    v_linked_name text;
BEGIN
    SELECT id_value INTO v_link_visitor_id
      FROM pg_temp.visitor_test_ids WHERE id_key = 'link_visitor';

    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_church_visitor_linkable_members();
    IF v_count <> 2 THEN
        RAISE EXCEPTION 'Church Admin should see only active, verified, email-confirmed same-church members for linking; got %', v_count;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.get_church_visitor_linkable_members()
         WHERE profile_id = '22222222-2222-4222-8222-222222222222'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.get_church_visitor_linkable_members()
         WHERE profile_id = '33333333-3333-4333-8333-333333333333'
    ) THEN
        RAISE EXCEPTION 'The member picker must contain only the two eligible verified Church Alpha members.';
    END IF;

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_link_visitor_id,
            '66666666-6666-4666-8666-666666666666',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'An unverified and unconfirmed member account was incorrectly linked';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_link_visitor_id,
            '44444444-4444-4444-8444-444444444444',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'A member from another church was incorrectly linked';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_link_visitor_id,
            '77777777-7777-4777-8777-777777777777',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'An allowlisted platform-admin Church Admin profile was incorrectly linked';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_link_visitor_id,
            '55555555-5555-4555-8555-555555555555',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'A platform administrator was incorrectly linked';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    PERFORM public.link_church_visitor_to_member(
        v_link_visitor_id,
        '22222222-2222-4222-8222-222222222222',
        'Confirmed identity with the individual'
    );

    -- Repeating the same link is idempotent; changing it requires a distinct audited correction workflow.
    PERFORM public.link_church_visitor_to_member(
        v_link_visitor_id,
        '22222222-2222-4222-8222-222222222222',
        'Confirmed identity with the individual'
    );

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_link_visitor_id,
            '33333333-3333-4333-8333-333333333333',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'An existing visitor-member link was incorrectly overwritten without a correction workflow';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    SELECT pg_catalog.count(*) INTO v_count
      FROM public.get_church_visitor_linkable_members();
    IF v_count <> 1 OR EXISTS (
        SELECT 1 FROM public.get_church_visitor_linkable_members()
         WHERE profile_id = '22222222-2222-4222-8222-222222222222'
    ) THEN
        RAISE EXCEPTION 'A linked member must disappear from the available member picker.';
    END IF;

    SELECT linked_profile_name INTO v_linked_name
      FROM public.get_church_visitors(100, 0)
     WHERE visitor_id = v_link_visitor_id;
    IF v_linked_name IS DISTINCT FROM 'Alpha Worker' THEN
        RAISE EXCEPTION 'Church visitor register should show the verified linked member name; got %', v_linked_name;
    END IF;

    v_duplicate_visitor_id := public.create_church_visitor(
        'Duplicate Link Candidate',
        'duplicate-link@example.test',
        NULL,
        'email',
        'staff_assisted',
        'welcome-v1',
        true,
        NULL
    );

    BEGIN
        PERFORM public.link_church_visitor_to_member(
            v_duplicate_visitor_id,
            '22222222-2222-4222-8222-222222222222',
            'Confirmed identity with the individual'
        );
        RAISE EXCEPTION 'The same member was incorrectly linked to two visitor records';
    EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
    END;
END;
$test$;

-- Withdrawal immediately clears contact details and revokes the assignment.
SELECT public.withdraw_church_visitor_consent((SELECT id_value FROM visitor_test_ids WHERE id_key = 'visitor'));
RESET ROLE;

DO $test$
DECLARE
    v_email text;
    v_phone text;
    v_preferred text;
    v_withdrawn timestamptz;
    v_status text;
    v_visitor_id uuid;
BEGIN
    SELECT id_value INTO v_visitor_id FROM pg_temp.visitor_test_ids WHERE id_key = 'visitor';
    SELECT email, phone, preferred_contact_method, consent_withdrawn_at
      INTO v_email, v_phone, v_preferred, v_withdrawn
      FROM private.church_visitors
     WHERE id = v_visitor_id;
    IF v_email IS NOT NULL OR v_phone IS NOT NULL OR v_preferred IS NOT NULL
       OR v_withdrawn IS NULL THEN
        RAISE EXCEPTION 'Consent withdrawal must clear visitor contact details';
    END IF;

    SELECT status INTO v_status
      FROM private.church_visitor_assignments
     WHERE visitor_id = v_visitor_id;
    IF v_status IS DISTINCT FROM 'revoked' THEN
        RAISE EXCEPTION 'Consent withdrawal must revoke active follow-up assignment';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.church_visitor_followup_log
         WHERE visitor_id = v_visitor_id
           AND operational_note IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Consent withdrawal must clear free-text operational notes';
    END IF;
END;
$test$;

-- Retention anonymization clears contact data and operational notes without deleting the visit ledger.
RESET ROLE;
DO $test$
DECLARE
    v_visitor_id uuid;
BEGIN
    SELECT id INTO v_visitor_id
      FROM private.church_visitors
     WHERE display_name = 'QR Visitor'
     ORDER BY created_at
     LIMIT 1;

    UPDATE private.church_visitors
       SET consent_given_at = pg_catalog.clock_timestamp() - INTERVAL '60 days'
     WHERE id = v_visitor_id;
END;
$test$;

SET ROLE service_role;
SELECT public.anonymize_expired_church_visitors();
RESET ROLE;

DO $test$
DECLARE
    v_name text;
    v_email text;
    v_phone text;
    v_anonymized timestamptz;
BEGIN
    SELECT display_name, email, phone, retention_anonymized_at
      INTO v_name, v_email, v_phone, v_anonymized
      FROM private.church_visitors
     WHERE retention_anonymized_at IS NOT NULL
     ORDER BY created_at
     LIMIT 1;
    IF v_name IS DISTINCT FROM 'Former visitor'
       OR v_email IS NOT NULL OR v_phone IS NOT NULL
       OR v_anonymized IS NULL THEN
        RAISE EXCEPTION 'Retention job must anonymize expired visitor contact details';
    END IF;
END;
$test$;

SELECT
    'PASS: private tables and grants, opt-in configuration, explicit consent, Church Admin-only access, assigned-worker scope, cross-church isolation, event scope, idempotent visits/intake, rate limit, verified member linking, consent withdrawal and retention anonymization'
    AS result;

-- P1-G visitor report runtime contract: seed deterministic aggregate-only scenarios in two churches.
\i supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql
\i supabase/migrations/20261217083300_add_visitor_report_export_audit.sql

INSERT INTO private.church_visitors (
    id, church_id, display_name, email, phone, preferred_contact_method,
    consent_version, capture_source, consent_given_at, created_at
) VALUES
    ('70000000-0000-4000-8000-000000000001',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Report New Visitor',
     'report-new@example.test','+256700000111','email','report-v1','staff_assisted',
     pg_catalog.statement_timestamp()-INTERVAL '5 days',
     pg_catalog.statement_timestamp()-INTERVAL '5 days'),
    ('70000000-0000-4000-8000-000000000002',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Report Returning Visitor',
     'report-return@example.test','+256700000222','phone','report-v1','church_qr',
     pg_catalog.statement_timestamp()-INTERVAL '20 days',
     pg_catalog.statement_timestamp()-INTERVAL '20 days'),
    ('70000000-0000-4000-8000-000000000003',
     'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Beta Report Visitor',
     'report-beta@example.test','+256700000333','email','report-v1','public_church',
     pg_catalog.statement_timestamp()-INTERVAL '5 days',
     pg_catalog.statement_timestamp()-INTERVAL '5 days'),
    ('70000000-0000-4000-8000-000000000004',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Withdrawn Report Visitor',
     'report-withdrawn@example.test','+256700000444','email','report-v1','staff_assisted',
     pg_catalog.statement_timestamp()-INTERVAL '30 days',
     pg_catalog.statement_timestamp()-INTERVAL '30 days'),
    ('70000000-0000-4000-8000-000000000005',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Former visitor',
     'report-former@example.test','+256700000555','email','report-v1','staff_assisted',
     pg_catalog.statement_timestamp()-INTERVAL '40 days',
     pg_catalog.statement_timestamp()-INTERVAL '40 days');

UPDATE private.church_visitors
   SET email = NULL,
       phone = NULL,
       preferred_contact_method = NULL,
       consent_withdrawn_at = pg_catalog.statement_timestamp()-INTERVAL '5 days 50 minutes'
 WHERE id = '70000000-0000-4000-8000-000000000004';

UPDATE private.church_visitors
   SET email = NULL,
       phone = NULL,
       preferred_contact_method = NULL,
       retention_anonymized_at = pg_catalog.statement_timestamp()-INTERVAL '5 days 60 minutes'
 WHERE id = '70000000-0000-4000-8000-000000000005';

INSERT INTO private.church_visitor_visits (
    church_id, visitor_id, attendance_session_id, visit_type, visited_at
) VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000001',
     '99999999-9999-4999-8999-999999999999','service',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 10 minutes'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000002',
     '99999999-9999-4999-8999-999999999999','service',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 30 minutes'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000002',
     NULL,'other',
     pg_catalog.statement_timestamp()-INTERVAL '15 days'),
    ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
     '70000000-0000-4000-8000-000000000003',
     NULL,'other',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 40 minutes');

INSERT INTO private.church_visitor_visits (
    church_id, visitor_id, source_event_id, visit_type, visited_at
) VALUES (
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '70000000-0000-4000-8000-000000000001',
    'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','event',
    pg_catalog.statement_timestamp()-INTERVAL '5 days 20 minutes'
);

INSERT INTO private.church_visitor_assignments (
    id, church_id, visitor_id, assigned_profile_id, assigned_by,
    status, due_at, assigned_at, completed_at
) VALUES
    ('71000000-0000-4000-8000-000000000001',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000001',
     '22222222-2222-4222-8222-222222222222',
     '11111111-1111-4111-8111-111111111111',
     'active', pg_catalog.statement_timestamp()+INTERVAL '2 days',
     pg_catalog.statement_timestamp()-INTERVAL '10 days', NULL),
    ('71000000-0000-4000-8000-000000000002',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000002',
     '22222222-2222-4222-8222-222222222222',
     '11111111-1111-4111-8111-111111111111',
     'active', pg_catalog.statement_timestamp()-INTERVAL '1 day',
     pg_catalog.statement_timestamp()-INTERVAL '10 days', NULL),
    ('71000000-0000-4000-8000-000000000003',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000001',
     '22222222-2222-4222-8222-222222222222',
     '11111111-1111-4111-8111-111111111111',
     'completed', pg_catalog.statement_timestamp()-INTERVAL '9 days',
     pg_catalog.statement_timestamp()-INTERVAL '10 days',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 1 hour'),
    ('71000000-0000-4000-8000-000000000004',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000002',
     '22222222-2222-4222-8222-222222222222',
     '11111111-1111-4111-8111-111111111111',
     'declined', pg_catalog.statement_timestamp()-INTERVAL '9 days',
     pg_catalog.statement_timestamp()-INTERVAL '10 days',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 2 hours');

INSERT INTO private.church_visitor_followup_log (
    church_id, visitor_id, assignment_id, actor_profile_id,
    action_type, contact_method, outcome, created_at
) VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000001',
     '71000000-0000-4000-8000-000000000001',
     '22222222-2222-4222-8222-222222222222',
     'contact_attempted','phone','attempted_no_answer',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 3 hours'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000001',
     '71000000-0000-4000-8000-000000000001',
     '22222222-2222-4222-8222-222222222222',
     'contacted','email','contacted',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 4 hours'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     '70000000-0000-4000-8000-000000000002',
     '71000000-0000-4000-8000-000000000002',
     '22222222-2222-4222-8222-222222222222',
     'meeting_scheduled','in_person','meeting_scheduled',
     pg_catalog.statement_timestamp()-INTERVAL '5 days 5 hours');

-- The worker report RPC is installed above. Revalidate role and verification
-- changes against a worker who has valid active assignments in this fixture.
UPDATE public.profiles
   SET role = 'super_admin'
 WHERE id = '22222222-2222-4222-8222-222222222222';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $report_role_changed$
BEGIN
    BEGIN
        PERFORM * FROM public.get_my_visitor_followup_report(
            pg_catalog.statement_timestamp() - INTERVAL '6 days',
            pg_catalog.statement_timestamp() - INTERVAL '4 days'
        );
        RAISE EXCEPTION 'A super_admin role retained worker follow-up report access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$report_role_changed$;
RESET ROLE;

UPDATE public.profiles
   SET role = 'member', is_verified = false
 WHERE id = '22222222-2222-4222-8222-222222222222';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $report_unverified_worker$
BEGIN
    BEGIN
        PERFORM * FROM public.get_my_visitor_followup_report(
            pg_catalog.statement_timestamp() - INTERVAL '6 days',
            pg_catalog.statement_timestamp() - INTERVAL '4 days'
        );
        RAISE EXCEPTION 'A worker whose verification was revoked retained report access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$report_unverified_worker$;
RESET ROLE;

UPDATE public.profiles
   SET role = 'member', is_verified = true
 WHERE id = '22222222-2222-4222-8222-222222222222';

-- Church Admin workload visibility follows Church Admin access, not the
-- assigned-worker verification gate. This admin is intentionally unverified.
UPDATE public.profiles
   SET is_verified = false
 WHERE id = '11111111-1111-4111-8111-111111111111';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $visitor_report$
DECLARE
    v_report record;
    v_from timestamptz := pg_catalog.statement_timestamp()-INTERVAL '6 days';
    v_to timestamptz := pg_catalog.statement_timestamp()-INTERVAL '4 days';
BEGIN
    SELECT * INTO STRICT v_report
      FROM public.get_church_visitor_report(v_from,v_to);

    IF v_report.consented_profiles_created <> 1
       OR v_report.identified_visits <> 3
       OR v_report.service_visits <> 2
       OR v_report.event_visits <> 1
       OR v_report.other_visits <> 0
       OR v_report.returning_visitors <> 1
       OR v_report.active_assignments <> 2
       OR v_report.overdue_active_assignments <> 1
       OR v_report.completed_assignments <> 1
       OR v_report.declined_assignments <> 1
       OR v_report.follow_up_actions <> 3
       OR v_report.contact_attempts <> 1
       OR v_report.contacted_actions <> 1
       OR v_report.meetings_scheduled <> 1
       OR v_report.member_links <> 0
       OR v_report.consent_withdrawals <> 1
       OR v_report.retention_anonymizations <> 1 THEN
        RAISE EXCEPTION 'Church visitor aggregate report totals did not match the fixture: %',v_report;
    END IF;

    BEGIN
        PERFORM * FROM public.get_church_visitor_report(
            pg_catalog.statement_timestamp()-INTERVAL '181 days',
            pg_catalog.statement_timestamp()
        );
        RAISE EXCEPTION 'Visitor report accepted a period longer than 180 days';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;

    -- The assigned-workload RPC is assignment-scoped, not role-labelled:
    -- an eligible Admin sees zero unless work is explicitly assigned to that profile.
    SELECT * INTO STRICT v_report
      FROM public.get_my_visitor_followup_report(v_from,v_to);
    IF v_report.active_assignments <> 0
       OR v_report.overdue_active_assignments <> 0
       OR v_report.follow_up_actions <> 0 THEN
        RAISE EXCEPTION 'Church Admin received another profile assigned workload: %',v_report;
    END IF;

    PERFORM public.record_visitor_report_export('visitor_followup',v_from,v_to,1);
END;
$visitor_report$;
RESET ROLE;

UPDATE public.profiles
   SET is_verified = true
 WHERE id = '11111111-1111-4111-8111-111111111111';

-- The assigned worker sees aggregate workload for their own assignments and actions only.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $worker_report$
DECLARE
    v_report record;
    v_from timestamptz := pg_catalog.statement_timestamp()-INTERVAL '6 days';
    v_to timestamptz := pg_catalog.statement_timestamp()-INTERVAL '4 days';
BEGIN
    SELECT * INTO STRICT v_report
      FROM public.get_my_visitor_followup_report(v_from,v_to);

    IF v_report.active_assignments <> 2
       OR v_report.overdue_active_assignments <> 1
       OR v_report.due_in_next_seven_days <> 1
       OR v_report.completed_assignments <> 1
       OR v_report.declined_assignments <> 1
       OR v_report.follow_up_actions <> 3
       OR v_report.contact_attempts <> 1
       OR v_report.contacted_actions <> 1
       OR v_report.meetings_scheduled <> 1 THEN
        RAISE EXCEPTION 'Assigned worker aggregate report totals did not match the fixture: %',v_report;
    END IF;

    PERFORM public.record_visitor_report_export('my_visitor_followup',v_from,v_to,1);
END;
$worker_report$;
RESET ROLE;

DO $visitor_export_audit$
BEGIN
    IF (SELECT count(*) FROM private.church_report_export_audit_log
         WHERE church_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
           AND actor_profile_id IN (
               '11111111-1111-4111-8111-111111111111',
               '22222222-2222-4222-8222-222222222222'
           )
           AND report_type IN ('visitor_followup','my_visitor_followup')
           AND row_count=1) <> 2 THEN
        RAISE EXCEPTION 'Visitor and worker aggregate export metadata was not audited';
    END IF;
    IF pg_catalog.has_table_privilege('authenticated','private.church_report_export_audit_log','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.church_report_export_audit_log','SELECT') THEN
        RAISE EXCEPTION 'Browser roles must not read the report export audit log directly';
    END IF;
END;
$visitor_export_audit$;

-- An unassigned member is denied both the worker aggregate report and its CSV audit RPC.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $unassigned_report$
DECLARE
    v_from timestamptz := pg_catalog.statement_timestamp()-INTERVAL '6 days';
    v_to timestamptz := pg_catalog.statement_timestamp()-INTERVAL '4 days';
BEGIN
    BEGIN
        PERFORM * FROM public.get_my_visitor_followup_report(v_from,v_to);
        RAISE EXCEPTION 'Unassigned member was incorrectly allowed to access the worker report';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM public.record_visitor_report_export('my_visitor_followup',v_from,v_to,1);
        RAISE EXCEPTION 'Unassigned member was incorrectly allowed to audit/export the worker report';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.get_church_visitor_report(v_from,v_to);
        RAISE EXCEPTION 'Unassigned member accessed the Church Admin visitor report';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$unassigned_report$;
RESET ROLE;

DO $unassigned_export_audit$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM private.church_report_export_audit_log
         WHERE actor_profile_id='33333333-3333-4333-8333-333333333333'
           AND report_type='my_visitor_followup'
    ) THEN
        RAISE EXCEPTION 'An unauthorised worker export was recorded in the audit log';
    END IF;
END;
$unassigned_export_audit$;

-- Church Beta sees only its own report totals; an allowlisted platform admin gets no visitor report bypass.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $beta_report$
DECLARE
    v_report record;
BEGIN
    SELECT * INTO STRICT v_report
      FROM public.get_church_visitor_report(
        pg_catalog.statement_timestamp()-INTERVAL '6 days',
        pg_catalog.statement_timestamp()-INTERVAL '4 days'
      );
    IF v_report.consented_profiles_created <> 1
       OR v_report.identified_visits <> 1
       OR v_report.active_assignments <> 0 THEN
        RAISE EXCEPTION 'Church Beta report included another church or missed its own fixture: %',v_report;
    END IF;
END;
$beta_report$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $platform_admin_denied$
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_visitor_report(
            pg_catalog.statement_timestamp()-INTERVAL '6 days',
            pg_catalog.statement_timestamp()-INTERVAL '4 days'
        );
        RAISE EXCEPTION 'Platform Admin unexpectedly received routine visitor reporting access';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$platform_admin_denied$;
RESET ROLE;

DO $visitor_report_security$
DECLARE
    v_church_report regprocedure := 'public.get_church_visitor_report(timestamptz,timestamptz)'::regprocedure;
    v_worker_report regprocedure := 'public.get_my_visitor_followup_report(timestamptz,timestamptz)'::regprocedure;
    v_worker_access_helper regprocedure := 'private.can_view_my_visitor_followup_report(uuid)'::regprocedure;
BEGIN
    FOREACH v_church_report IN ARRAY ARRAY[v_church_report,v_worker_report] LOOP
        IF NOT pg_catalog.has_function_privilege('authenticated',v_church_report,'EXECUTE')
           OR pg_catalog.has_function_privilege('anon',v_church_report,'EXECUTE')
           OR pg_catalog.has_function_privilege('service_role',v_church_report,'EXECUTE') THEN
            RAISE EXCEPTION 'Visitor report RPC execute grants are not restricted to authenticated: %',v_church_report;
        END IF;
        IF EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p
            CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
            WHERE p.oid=v_church_report AND a.grantee=0 AND a.privilege_type='EXECUTE'
        ) THEN
            RAISE EXCEPTION 'PUBLIC retains EXECUTE on visitor report RPC: %',v_church_report;
        END IF;
        IF NOT (SELECT prosecdef AND proconfig @> ARRAY['search_path=""']::text[]
                  FROM pg_catalog.pg_proc WHERE oid=v_church_report)
           OR pg_catalog.pg_get_userbyid((SELECT proowner FROM pg_catalog.pg_proc WHERE oid=v_church_report)) <> 'postgres' THEN
            RAISE EXCEPTION 'Visitor report RPC must be postgres-owned, SECURITY DEFINER and search_path empty: %',v_church_report;
        END IF;
    END LOOP;

    IF pg_catalog.has_function_privilege('authenticated',v_worker_access_helper,'EXECUTE')
       OR pg_catalog.has_function_privilege('anon',v_worker_access_helper,'EXECUTE')
       OR pg_catalog.has_function_privilege('service_role',v_worker_access_helper,'EXECUTE')
       OR EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p
            CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
            WHERE p.oid=v_worker_access_helper
              AND a.grantee=0
              AND a.privilege_type='EXECUTE'
       )
       OR NOT (SELECT prosecdef AND proconfig @> ARRAY['search_path=""']::text[]
                 FROM pg_catalog.pg_proc WHERE oid=v_worker_access_helper)
       OR pg_catalog.pg_get_userbyid((SELECT proowner FROM pg_catalog.pg_proc WHERE oid=v_worker_access_helper)) <> 'postgres' THEN
        RAISE EXCEPTION 'Worker report access helper must remain postgres-owned, SECURITY DEFINER, empty-search-path and non-executable by browser roles.';
    END IF;
END;
$visitor_report_security$;

SELECT 'PASS: P1-G visitor aggregate metrics, return visits, assignment isolation, withdrawal/retention filtering and report RPC security' AS result;
