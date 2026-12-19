-- Disposable PostgreSQL 17 runtime acceptance for the W1 schema candidate.
-- This fixture creates only synthetic auth/identity rows and rolls everything back.
\set ON_ERROR_STOP on

BEGIN;

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon') THEN
        CREATE ROLE anon NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
        CREATE ROLE service_role NOLOGIN BYPASSRLS;
    END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULL::uuid;
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    status text NOT NULL
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    church_id uuid,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    role text NOT NULL
);

INSERT INTO public.churches (id, status) VALUES
    ('00000000-0000-0000-0000-000000000001', 'approved'),
    ('00000000-0000-0000-0000-000000000002', 'approved'),
    ('00000000-0000-0000-0000-000000000003', 'pending');

INSERT INTO public.profiles (id, church_id, status, is_blocked, role) VALUES
    ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'active', false, 'member'),
    ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'active', false, 'member'),
    ('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000001', 'inactive', false, 'member'),
    ('10000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 'active', true, 'member'),
    ('10000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000001', 'active', false, 'member'),
    ('10000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000001', 'active', false, 'member'),
    ('10000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000003', 'active', false, 'member');

\ir fixtures/benevolence-w1-schema-candidate.sql

INSERT INTO private.benevolence_cases (id, church_id, requester_profile_id, category_code)
VALUES
    ('20000000-0000-0000-0000-000000000001',
     '00000000-0000-0000-0000-000000000001',
     '10000000-0000-0000-0000-000000000001',
     'basic_needs'),
    ('20000000-0000-0000-0000-000000000002',
     '00000000-0000-0000-0000-000000000002',
     '10000000-0000-0000-0000-000000000002',
     'transport');

INSERT INTO private.benevolence_case_private_details (church_id, case_id, request_summary)
VALUES (
    '00000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    'Synthetic test-only request summary.'
);

INSERT INTO private.benevolence_consent_snapshots (
    church_id, case_id, notice_code, notice_version, notice_text_snapshot,
    purpose_code, accepted_by_profile_id
) VALUES (
    '00000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    'benevolence_intake',
    'test-v1',
    'Synthetic notice used only by the disposable PostgreSQL runtime fixture.',
    'request_assessment',
    '10000000-0000-0000-0000-000000000001'
);

INSERT INTO private.benevolence_assignments (
    church_id, case_id, assignee_profile_id, assigned_by_profile_id
) VALUES (
    '00000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000005',
    '10000000-0000-0000-0000-000000000006'
);

INSERT INTO private.benevolence_case_events (
    church_id, case_id, actor_profile_id, event_code
) VALUES (
    '00000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000001',
    'case_submitted'
);

DO $assertions$
DECLARE
    v_table text;
    v_rls_enabled boolean;
    v_rls_forced boolean;
    v_row_count integer;
    v_relid oid;
    v_policy_count integer;
BEGIN
    IF pg_catalog.current_setting('server_version_num')::integer < 170000 THEN
        RAISE EXCEPTION 'Runtime fixture requires PostgreSQL 17 or later';
    END IF;

    -- All private relations are FORCE RLS and have no permissive policies.
    FOREACH v_table IN ARRAY ARRAY[
        'benevolence_cases',
        'benevolence_case_private_details',
        'benevolence_consent_snapshots',
        'benevolence_assignments',
        'benevolence_case_events'
    ] LOOP
        SELECT c.oid, c.relrowsecurity, c.relforcerowsecurity
          INTO v_relid, v_rls_enabled, v_rls_forced
          FROM pg_catalog.pg_class AS c
          JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = 'private' AND c.relname = v_table;

        IF v_relid IS NULL OR v_rls_enabled IS NOT TRUE OR v_rls_forced IS NOT TRUE THEN
            RAISE EXCEPTION 'RLS or FORCE RLS is missing on private.%', v_table;
        END IF;

        SELECT pg_catalog.count(*)::integer INTO v_policy_count
          FROM pg_catalog.pg_policies
         WHERE schemaname = 'private' AND tablename = v_table;

        IF v_policy_count <> 0 THEN
            RAISE EXCEPTION 'W1 must have no client RLS policies on private.%', v_table;
        END IF;

        IF has_table_privilege('anon', 'private.' || v_table, 'SELECT')
           OR has_table_privilege('anon', 'private.' || v_table, 'INSERT')
           OR has_table_privilege('anon', 'private.' || v_table, 'UPDATE')
           OR has_table_privilege('anon', 'private.' || v_table, 'DELETE')
           OR has_table_privilege('authenticated', 'private.' || v_table, 'SELECT')
           OR has_table_privilege('authenticated', 'private.' || v_table, 'INSERT')
           OR has_table_privilege('authenticated', 'private.' || v_table, 'UPDATE')
           OR has_table_privilege('authenticated', 'private.' || v_table, 'DELETE')
           OR has_table_privilege('service_role', 'private.' || v_table, 'SELECT')
           OR has_table_privilege('service_role', 'private.' || v_table, 'INSERT')
           OR has_table_privilege('service_role', 'private.' || v_table, 'UPDATE')
           OR has_table_privilege('service_role', 'private.' || v_table, 'DELETE') THEN
            RAISE EXCEPTION 'A client/service role has direct privileges on private.%', v_table;
        END IF;
    END LOOP;

    IF has_function_privilege('anon', 'private.benevolence_assert_case_scope()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.benevolence_assert_case_scope()', 'EXECUTE')
       OR has_function_privilege('service_role', 'private.benevolence_assert_case_scope()', 'EXECUTE')
       OR has_function_privilege('anon', 'private.benevolence_assert_assignment_scope()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.benevolence_assert_assignment_scope()', 'EXECUTE')
       OR has_function_privilege('service_role', 'private.benevolence_assert_assignment_scope()', 'EXECUTE')
       OR has_function_privilege('anon', 'private.benevolence_reject_immutable_change()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.benevolence_reject_immutable_change()', 'EXECUTE')
       OR has_function_privilege('service_role', 'private.benevolence_reject_immutable_change()', 'EXECUTE') THEN
        RAISE EXCEPTION 'An internal Benevolence trigger function is directly executable by an API role';
    END IF;

    -- The requester must belong to the same approved church and be active/unblocked.
    BEGIN
        INSERT INTO private.benevolence_cases (church_id, requester_profile_id, category_code)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000002', 'foreign_member');
        RAISE EXCEPTION 'Expected foreign-church requester to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_cases (church_id, requester_profile_id, category_code)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000003', 'inactive_member');
        RAISE EXCEPTION 'Expected inactive requester to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_cases (church_id, requester_profile_id, category_code)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000004', 'blocked_member');
        RAISE EXCEPTION 'Expected blocked requester to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_cases (church_id, requester_profile_id, category_code)
        VALUES ('00000000-0000-0000-0000-000000000003',
                '10000000-0000-0000-0000-000000000007', 'pending_church');
        RAISE EXCEPTION 'Expected unapproved church to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Case/assignment composite key prevents a row from crossing church scope.
    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000002',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000002'
        );
        RAISE EXCEPTION 'Expected cross-church assignment to be rejected';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_case_private_details (church_id, case_id, request_summary)
        VALUES (
            '00000000-0000-0000-0000-000000000002',
            '20000000-0000-0000-0000-000000000001',
            'Cross-church detail must be rejected.'
        );
        RAISE EXCEPTION 'Expected cross-church case detail to be rejected';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    BEGIN
        UPDATE private.benevolence_cases
           SET church_id = '00000000-0000-0000-0000-000000000002'
         WHERE id = '20000000-0000-0000-0000-000000000001';
        RAISE EXCEPTION 'Expected case church transfer to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        UPDATE private.benevolence_assignments
           SET church_id = '00000000-0000-0000-0000-000000000002',
               case_id = '20000000-0000-0000-0000-000000000002'
         WHERE case_id = '20000000-0000-0000-0000-000000000001';
        RAISE EXCEPTION 'Expected assignment target mutation to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000003',
            '10000000-0000-0000-0000-000000000006'
        );
        RAISE EXCEPTION 'Expected inactive same-church assignee to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000004',
            '10000000-0000-0000-0000-000000000006'
        );
        RAISE EXCEPTION 'Expected blocked same-church assignee to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000005',
            '10000000-0000-0000-0000-000000000003'
        );
        RAISE EXCEPTION 'Expected inactive assigning actor to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000006'
        );
        RAISE EXCEPTION 'Expected foreign-church assignee to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000005',
            '10000000-0000-0000-0000-000000000002'
        );
        RAISE EXCEPTION 'Expected foreign-church assigning actor to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        UPDATE private.benevolence_consent_snapshots
           SET notice_text_snapshot = 'Tampered notice'
         WHERE case_id = '20000000-0000-0000-0000-000000000001';
        RAISE EXCEPTION 'Expected consent snapshot mutation to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        DELETE FROM private.benevolence_case_events
         WHERE case_id = '20000000-0000-0000-0000-000000000001';
        RAISE EXCEPTION 'Expected lifecycle event deletion to be rejected';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Profile deletion anonymizes identity references without deleting the case,
    -- consent evidence, assignment history or immutable lifecycle event.
    DELETE FROM public.profiles
     WHERE id = '10000000-0000-0000-0000-000000000001';

    IF EXISTS (
        SELECT 1 FROM private.benevolence_cases
         WHERE id = '20000000-0000-0000-0000-000000000001'
           AND requester_profile_id IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Requester profile deletion did not anonymize the case reference';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.benevolence_consent_snapshots
         WHERE case_id = '20000000-0000-0000-0000-000000000001'
           AND accepted_by_profile_id IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Requester profile deletion did not anonymize immutable consent identity';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.benevolence_case_events
         WHERE case_id = '20000000-0000-0000-0000-000000000001'
           AND actor_profile_id IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Requester profile deletion did not anonymize immutable audit identity';
    END IF;

    DELETE FROM public.profiles
     WHERE id IN (
        '10000000-0000-0000-0000-000000000005',
        '10000000-0000-0000-0000-000000000006'
     );
    IF EXISTS (
        SELECT 1 FROM private.benevolence_assignments
         WHERE case_id = '20000000-0000-0000-0000-000000000001'
           AND (assignee_profile_id IS NOT NULL OR assigned_by_profile_id IS NOT NULL)
    ) THEN
        RAISE EXCEPTION 'Deleted assignment profiles were not anonymized';
    END IF;

    -- Recreate two disposable active same-church identities after exercising
    -- profile deletion so the remaining constraint checks have valid actors.
    INSERT INTO public.profiles (id, church_id, status, is_blocked, role) VALUES
        ('10000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-000000000001', 'active', false, 'member'),
        ('10000000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000001', 'active', false, 'member');

    -- Database constraints reject unsupported status values and duplicate
    -- active assignments for the same case/assignee.
    BEGIN
        INSERT INTO private.benevolence_cases (church_id, requester_profile_id, category_code, status)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000008', 'bad_status', 'paid');
        RAISE EXCEPTION 'Expected invalid case status to be rejected';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    INSERT INTO private.benevolence_assignments (
        church_id, case_id, assignee_profile_id, assigned_by_profile_id
    ) VALUES (
        '00000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000008',
        '10000000-0000-0000-0000-000000000009'
    );

    BEGIN
        INSERT INTO private.benevolence_assignments (
            church_id, case_id, assignee_profile_id, assigned_by_profile_id
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000008',
            '10000000-0000-0000-0000-000000000009'
        );
        RAISE EXCEPTION 'Expected duplicate active assignment to be rejected';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
END;
$assertions$;

-- Explicitly prove FORCE RLS is an independent denial layer, even if a future
-- operator accidentally grants table access. These temporary grants roll back.
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON
    private.benevolence_cases,
    private.benevolence_case_private_details,
    private.benevolence_consent_snapshots,
    private.benevolence_assignments,
    private.benevolence_case_events
TO authenticated;

SET LOCAL ROLE authenticated;
DO $rls$
DECLARE
    v_count integer;
    v_rows integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.benevolence_cases;

    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FORCE RLS without a policy exposed Benevolence cases';
    END IF;

    UPDATE private.benevolence_cases
       SET status = 'closed'
     WHERE id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 0 THEN
        RAISE EXCEPTION 'FORCE RLS allowed an update without a policy';
    END IF;

    BEGIN
        INSERT INTO private.benevolence_cases (
            church_id, requester_profile_id, category_code
        ) VALUES (
            '00000000-0000-0000-0000-000000000001',
            '10000000-0000-0000-0000-000000000008',
            'rls_insert'
        );
        RAISE EXCEPTION 'Expected RLS to reject direct insert';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$rls$;
RESET ROLE;

ROLLBACK;
