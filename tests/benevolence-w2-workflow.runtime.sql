-- Disposable PostgreSQL 17 W1 + W2 runtime acceptance.
-- Synthetic identities only. Any enabled settings are test fixtures inside
-- this rolled-back transaction, not shared Staging or launch authorization.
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
SET search_path = ''
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.churches (id uuid PRIMARY KEY, status text NOT NULL);
CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    church_id uuid,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    role text NOT NULL,
    display_name text,
    full_name text
);

INSERT INTO public.churches (id, status) VALUES
    ('00000000-0000-0000-0000-000000000001', 'approved'),
    ('00000000-0000-0000-0000-000000000002', 'approved'),
    ('00000000-0000-0000-0000-000000000003', 'pending');

INSERT INTO public.profiles (id, church_id, status, is_blocked, role, display_name) VALUES
    ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'active', false, 'member', 'Member One'),
    ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', 'active', false, 'member', 'Member Two'),
    ('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000001', 'active', false, 'church_admin', 'Church Admin'),
    ('10000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 'active', false, 'member', 'Assessor One'),
    ('10000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000001', 'active', false, 'member', 'Assessor Two'),
    ('10000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000001', 'active', false, 'member', 'Coordinator'),
    ('10000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000002', 'active', false, 'member', 'Foreign Member'),
    ('10000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-000000000001', 'inactive', false, 'member', 'Inactive Member'),
    ('10000000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000001', 'active', true, 'member', 'Blocked Member');

\ir ../supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql

-- Absent configuration must deny intake.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
DO $disabled_intake$
DECLARE
    v_access record;
BEGIN
    SELECT * INTO v_access FROM public.benevolence_get_my_access();
    IF v_access.member_eligible IS NOT TRUE OR v_access.intake_enabled IS NOT FALSE
       OR v_access.can_manage_appointments IS NOT FALSE THEN
        RAISE EXCEPTION 'Access projection did not keep intake disabled before church settings exist';
    END IF;
    BEGIN
        PERFORM * FROM public.benevolence_submit_request('food_household', 'Synthetic request only.', 'test-v1', true);
        RAISE EXCEPTION 'Expected intake to fail closed when settings are absent';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$disabled_intake$;
RESET ROLE;

-- Synthetic legal/controller/notice/retention readiness, used only to exercise
-- successful RPC paths in this disposable test. No real notice or approval is implied.
INSERT INTO private.benevolence_church_settings (
    church_id, intake_enabled, feature_policy_approved_at,
    local_legal_reviewed_at, church_controller_approved_at,
    notice_code, notice_version, notice_text_snapshot, purpose_code,
    retention_policy_version, retention_policy_approved_at,
    retention_worker_heartbeat_at
) VALUES (
    '00000000-0000-0000-0000-000000000001', true, pg_catalog.clock_timestamp(),
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp(),
    'benevolence_intake', 'test-v1', 'Synthetic notice; not approved wording.',
    'request_assessment', 'test-retention-v1',
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
);

-- Member submits for themself; the church is derived from auth.uid().
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
SELECT case_id AS member_case_id
FROM public.benevolence_submit_request('food_household', 'Synthetic member request.', 'test-v1', true)
\gset
SELECT pg_catalog.set_config('test.member_case_id', :'member_case_id', true);

DO $member_receipt$
DECLARE
    v_count integer;
    v_status text;
BEGIN
    SELECT pg_catalog.count(*), pg_catalog.max(case_status)
      INTO v_count, v_status
      FROM public.benevolence_get_my_requests();
    IF v_count <> 1 OR v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Member receipt did not return only the member own case';
    END IF;

    PERFORM 1 FROM public.benevolence_get_my_access() AS access_row
     WHERE access_row.member_eligible IS TRUE
       AND access_row.intake_enabled IS TRUE
       AND access_row.can_manage_appointments IS FALSE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Eligible member did not receive the enabled intake access projection';
    END IF;

    BEGIN
        PERFORM * FROM public.benevolence_submit_request('free_text_other', 'Not an approved category.', 'test-v1', true);
        RAISE EXCEPTION 'Expected unsupported category to be rejected';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.benevolence_submit_request('transport', 'No consent supplied.', 'test-v1', false);
        RAISE EXCEPTION 'Expected missing affirmative consent to be rejected';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.benevolence_submit_request('transport', 'Synthetic request.', 'wrong-version', true);
        RAISE EXCEPTION 'Expected stale notice version to be rejected';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END;
$member_receipt$;
RESET ROLE;

-- A stale retention heartbeat fails closed, even where the intake switch is on.
UPDATE private.benevolence_church_settings
   SET retention_worker_heartbeat_at = pg_catalog.clock_timestamp() - interval '48 hours'
 WHERE church_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', true);
DO $stale_heartbeat$
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_submit_request('transport', NULL, 'test-v1', true);
        RAISE EXCEPTION 'Expected stale retention heartbeat to block intake';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$stale_heartbeat$;
RESET ROLE;
UPDATE private.benevolence_church_settings
   SET retention_worker_heartbeat_at = pg_catalog.clock_timestamp()
 WHERE church_id = '00000000-0000-0000-0000-000000000001';

-- Church Admin appoints coordinator and two assessors through audited RPCs.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', true);
SELECT public.benevolence_admin_grant_appointment('10000000-0000-0000-0000-000000000006', 'coordinator', 'initial_appointment');
SELECT public.benevolence_admin_grant_appointment('10000000-0000-0000-0000-000000000004', 'assessor', 'initial_appointment');
SELECT public.benevolence_admin_grant_appointment('10000000-0000-0000-0000-000000000005', 'assessor', 'initial_appointment');
SELECT public.benevolence_admin_grant_appointment('10000000-0000-0000-0000-000000000001', 'assessor', 'conflict_test');
DO $admin_roster$
DECLARE
    v_members integer;
    v_appointments integer;
    v_access record;
BEGIN
    SELECT pg_catalog.count(*) INTO v_members
      FROM public.benevolence_admin_list_eligible_members();
    SELECT pg_catalog.count(*) INTO v_appointments
      FROM public.benevolence_admin_list_appointments();
    SELECT * INTO v_access FROM public.benevolence_get_my_access();
    IF v_members <> 6 OR v_appointments <> 4
       OR v_access.can_manage_appointments IS NOT TRUE THEN
        RAISE EXCEPTION 'Church Admin appointment projections returned unexpected scope';
    END IF;
END;
$admin_roster$;
RESET ROLE;

-- Coordinator can see queue metadata and the appointed assessor roster, not narrative.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', true);
DO $coordinator$
DECLARE
    v_count integer;
    v_assessors integer;
BEGIN
    PERFORM 1 FROM public.benevolence_get_my_access() AS access_row
     WHERE access_row.can_coordinate IS TRUE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Coordinator access projection did not grant its appointed capability'; END IF;

    SELECT pg_catalog.count(*) INTO v_count FROM public.benevolence_coordinator_list_queue(50);
    IF v_count <> 1 THEN RAISE EXCEPTION 'Coordinator queue did not return the expected metadata row'; END IF;

    SELECT pg_catalog.count(*) INTO v_assessors FROM public.benevolence_coordinator_list_assessors();
    IF v_assessors <> 3 THEN RAISE EXCEPTION 'Coordinator assessor roster did not return three appointed assessors'; END IF;

    BEGIN
        PERFORM public.benevolence_coordinator_assign_assessor(
            pg_catalog.current_setting('test.member_case_id')::uuid,
            '10000000-0000-0000-0000-000000000001',
            'requester_conflict'
        );
        RAISE EXCEPTION 'A requester who is appointed Assessor was assigned to their own case';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.benevolence_assessor_get_assigned_case(
            pg_catalog.current_setting('test.member_case_id')::uuid
        );
        RAISE EXCEPTION 'Coordinator unexpectedly read private assigned-case data';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$coordinator$;

SELECT public.benevolence_coordinator_assign_assessor(
    :'member_case_id'::uuid, '10000000-0000-0000-0000-000000000004', 'initial_assignment'
);
RESET ROLE;

-- The assigned assessor reads the private explanation and submits a structured
-- non-binding assessment. An information request does not create an approval.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', true);
DO $assessor$
DECLARE
    v_summary text;
    v_status text;
BEGIN
    SELECT request_summary INTO v_summary
      FROM public.benevolence_assessor_get_assigned_case(
        pg_catalog.current_setting('test.member_case_id')::uuid
      );
    IF v_summary <> 'Synthetic member request.' THEN
        RAISE EXCEPTION 'Assigned assessor did not receive the private case summary';
    END IF;

    PERFORM 1 FROM public.benevolence_assessor_list_my_assignments() AS assignment_row
     WHERE assignment_row.case_id = pg_catalog.current_setting('test.member_case_id')::uuid
       AND assignment_row.has_open_information_request IS FALSE
       AND assignment_row.assessment_submitted IS FALSE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Assessor assignment list did not return the current assignment with safe status flags';
    END IF;

    PERFORM public.benevolence_assessor_request_information(
        pg_catalog.current_setting('test.member_case_id')::uuid, 'confirm_timing'
    );

    SELECT case_status INTO v_status FROM public.benevolence_get_my_requests();
    IF v_status <> 'more_information' THEN
        RAISE EXCEPTION 'Member receipt did not show the neutral information-needed status';
    END IF;
END;
$assessor$;
RESET ROLE;

SELECT id AS information_request_id
FROM private.benevolence_information_requests
WHERE case_id = :'member_case_id'::uuid AND request_status = 'open'
\gset
SELECT pg_catalog.set_config('test.information_request_id', :'information_request_id', true);

-- Only the original requester can respond.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
SELECT public.benevolence_member_respond_information(
    :'information_request_id'::uuid, 'Synthetic timing response.'
);
RESET ROLE;

-- Reassignment revokes the original assessor's case access immediately.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', true);
SELECT public.benevolence_coordinator_assign_assessor(
    :'member_case_id'::uuid, '10000000-0000-0000-0000-000000000005', 'workload_rebalance'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', true);
DO $revoked_assignment$
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_assessor_get_assigned_case(
            pg_catalog.current_setting('test.member_case_id')::uuid
        );
        RAISE EXCEPTION 'Previous assessor retained access after reassignment';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$revoked_assignment$;
RESET ROLE;

-- The newly assigned Assessor receives the member response and submits the non-binding assessment.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', true);
DO $response_visibility$
DECLARE
    v_count integer;
    v_response text;
    v_case_status text;
BEGIN
    PERFORM 1 FROM public.benevolence_assessor_list_my_assignments() AS assignment_row
     WHERE assignment_row.case_id = pg_catalog.current_setting('test.member_case_id')::uuid
       AND assignment_row.assessment_submitted IS FALSE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'New assessor did not receive the reassigned case';
    END IF;

    SELECT pg_catalog.count(*), pg_catalog.max(response_summary)
      INTO v_count, v_response
      FROM public.benevolence_assessor_list_information_responses(
        pg_catalog.current_setting('test.member_case_id')::uuid
      );
    IF v_count <> 1 OR v_response <> 'Synthetic timing response.' THEN
        RAISE EXCEPTION 'Assigned assessor could not read the member response';
    END IF;

    PERFORM public.benevolence_assessor_submit_assessment(
        pg_catalog.current_setting('test.member_case_id')::uuid,
        'confirmed', 'confirmed', 'routine', 'supports_review', 'not_checked'
    );

    -- Check the member receipt as the original requester, then restore the
    -- assigned Assessor identity for the assessor-only projection below.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '10000000-0000-0000-0000-000000000001',
        true
    );

    SELECT case_status INTO v_case_status
      FROM public.benevolence_get_my_requests()
     WHERE case_id = pg_catalog.current_setting('test.member_case_id')::uuid;
    IF v_case_status IS DISTINCT FROM 'awaiting_decision' THEN
        RAISE EXCEPTION 'Submitted assessment did not move the member case to awaiting_decision';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '10000000-0000-0000-0000-000000000005',
        true
    );

    PERFORM 1 FROM public.benevolence_assessor_list_my_assignments() AS assignment_row
     WHERE assignment_row.case_id = pg_catalog.current_setting('test.member_case_id')::uuid
       AND assignment_row.case_status = 'awaiting_decision'
       AND assignment_row.assessment_submitted IS TRUE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Submitted assessment did not move to awaiting_decision with a completed assessor projection';
    END IF;
END;
$response_visibility$;
RESET ROLE;

-- Completed assessments leave the Coordinator queue and cannot be reassigned.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', true);
DO $completed_case_not_routable$
DECLARE
    v_count integer;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count
      FROM public.benevolence_coordinator_list_queue(50);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Completed assessment remained in the Coordinator open queue';
    END IF;

    BEGIN
        PERFORM public.benevolence_coordinator_assign_assessor(
            pg_catalog.current_setting('test.member_case_id')::uuid,
            '10000000-0000-0000-0000-000000000004',
            'post_assessment_reassign'
        );
        RAISE EXCEPTION 'Coordinator reassigned a case after assessment was submitted';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$completed_case_not_routable$;
RESET ROLE;

-- Revoke the second assessor appointment as Church Admin.
RESET ROLE;
SELECT id AS appointment_id
FROM private.benevolence_staff_appointments
WHERE profile_id = '10000000-0000-0000-0000-000000000005'
  AND capability_code = 'assessor' AND appointment_status = 'active'
\gset
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', true);
SELECT public.benevolence_admin_revoke_appointment(:'appointment_id'::uuid, 'appointment_ended');
RESET ROLE;

DO $appointment_revocation_cascade$
BEGIN
    IF EXISTS (
        SELECT 1 FROM private.benevolence_assignments AS a
         WHERE a.case_id = pg_catalog.current_setting('test.member_case_id')::uuid
           AND a.assignee_profile_id = '10000000-0000-0000-0000-000000000005'
           AND a.assignment_status = 'active'
    ) THEN
        RAISE EXCEPTION 'Revoking Assessor appointment did not revoke active case assignments';
    END IF;
END;
$appointment_revocation_cascade$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', true);
DO $revoked_appointment$
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_assessor_get_assigned_case(
            pg_catalog.current_setting('test.member_case_id')::uuid
        );
        RAISE EXCEPTION 'Assessor retained access after appointment revocation';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$revoked_appointment$;
RESET ROLE;

-- A new appointment must not restore an old revoked case assignment.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', true);
SELECT public.benevolence_admin_grant_appointment(
    '10000000-0000-0000-0000-000000000005', 'assessor', 'fresh_appointment'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', true);
DO $reappointment_no_restore$
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_assessor_get_assigned_case(
            pg_catalog.current_setting('test.member_case_id')::uuid
        );
        RAISE EXCEPTION 'A new appointment restored an old revoked case assignment';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$reappointment_no_restore$;
RESET ROLE;

-- Blocked member cannot read even their own status.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000009', true);
DO $blocked_member$
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_get_my_requests();
        RAISE EXCEPTION 'Blocked member unexpectedly received a receipt';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$blocked_member$;
RESET ROLE;

-- Verify table/function ACL and FORCE-RLS boundaries from the database owner.
DO $privileges$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'benevolence_church_settings', 'benevolence_staff_appointments',
        'benevolence_staff_appointment_events', 'benevolence_assessments',
        'benevolence_information_requests', 'benevolence_information_responses'
    ] LOOP
        IF has_table_privilege('anon', 'private.' || v_table, 'SELECT')
           OR has_table_privilege('authenticated', 'private.' || v_table, 'SELECT')
           OR has_table_privilege('service_role', 'private.' || v_table, 'SELECT')
           OR EXISTS (
               SELECT 1 FROM pg_catalog.pg_policies
                WHERE schemaname = 'private' AND tablename = v_table
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_class c
               JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'private' AND c.relname = v_table
                  AND c.relrowsecurity AND c.relforcerowsecurity
           ) THEN
            RAISE EXCEPTION 'W2 private-table privilege/RLS contract failed for %', v_table;
        END IF;
    END LOOP;

    IF has_function_privilege('anon', 'public.benevolence_submit_request(text,text,text,boolean)', 'EXECUTE')
       OR has_function_privilege('service_role', 'public.benevolence_submit_request(text,text,text,boolean)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.benevolence_submit_request(text,text,text,boolean)', 'EXECUTE')
       OR has_function_privilege('anon', 'private.benevolence_actor_has_appointment(uuid,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.benevolence_actor_has_appointment(uuid,text)', 'EXECUTE')
       OR has_function_privilege('service_role', 'private.benevolence_actor_has_appointment(uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'W2 function EXECUTE grants are not restricted as expected';
    END IF;
END;
$privileges$;

ROLLBACK;
