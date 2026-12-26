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

DO $test$
DECLARE
    v_request_one uuid;
    v_request_two uuid;
    v_request_three uuid;
    v_request_four uuid;
    v_assignment uuid;
    v_count integer;
    v_status text;
    v_retention timestamptz;
    v_retention_days integer;
    v_requester uuid;
    v_appointment_id uuid;
    v_note_id uuid;
    v_note_count integer;
    v_appointment_count integer;
    v_reminders_sent integer;
    v_policy record;
BEGIN
    -- No policy row means no intake; no caller-supplied church scope is accepted.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', false);
    BEGIN
        PERFORM public.submit_pastoral_care_request('home_visit', 'p2a-v1');
        RAISE EXCEPTION 'Expected disabled intake to reject submission';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    -- A same-church Church Admin explicitly configures the notice and retention.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    -- An Admin cannot enable intake until at least one eligible Pastor is routed.
    BEGIN
        PERFORM public.set_pastoral_care_intake_policy(
            '00000000-0000-0000-0000-000000000001',
            true,
            'p2a-v1',
            'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
            30
        );
        RAISE EXCEPTION 'Expected enabling intake without a Pastor route to fail';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    PERFORM public.set_pastoral_care_routes(
        '00000000-0000-0000-0000-000000000001',
        ARRAY['10000000-0000-0000-0000-000000000004'::uuid]
    );

    -- The Church Admin cannot self-attest that a scheduled purge exists.
    BEGIN
        PERFORM public.set_pastoral_care_retention_scheduler_configured(true);
        RAISE EXCEPTION 'Expected authenticated scheduler configuration to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Even with a valid Pastor route and consent details, intake remains off
    -- until the trusted scheduler has been configured and completed a purge.
    BEGIN
        PERFORM public.set_pastoral_care_intake_policy(
            '00000000-0000-0000-0000-000000000001',
            true,
            'p2a-v1',
            'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
            30
        );
        RAISE EXCEPTION 'Expected enablement without retention scheduler heartbeat to fail';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    -- The database-owned runner supplies the service-role claim only within
    -- its own transaction-local scope, then restores the authenticated claim.
    SELECT public.run_pastoral_care_retention_job() INTO v_count;
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Initial retention heartbeat unexpectedly deleted a request';
    END IF;
    IF current_setting('request.jwt.claim.role', true) IS DISTINCT FROM 'authenticated' THEN
        RAISE EXCEPTION 'The scheduled runner did not restore the caller role claim';
    END IF;

    PERFORM public.set_pastoral_care_intake_policy(
        '00000000-0000-0000-0000-000000000001',
        true,
        'p2a-v1',
        'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
        30
    );
    SELECT * INTO v_policy
      FROM public.get_pastoral_care_admin_policy('00000000-0000-0000-0000-000000000001');
    IF v_policy.is_enabled IS NOT TRUE
       OR v_policy.consent_version <> 'p2a-v1'
       OR v_policy.retention_days <> 30
       OR v_policy.consent_text NOT LIKE 'By submitting this request%'
       OR v_policy.retention_job_ready IS NOT TRUE THEN
        RAISE EXCEPTION 'Church Admin policy reader must return the saved active configuration';
    END IF;
    SELECT count(*) INTO v_count
      FROM public.get_pastoral_care_route_roster();
    IF v_count <> 2 THEN
        RAISE EXCEPTION 'Church Admin roster must include only the two active same-church Pastors; got %', v_count;
    END IF;

    -- Platform Super Admin must not inherit the generic church-content bypass
    -- for pastoral-care policy, route roster or route mutation.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', false);
    BEGIN
        PERFORM public.set_pastoral_care_intake_policy(
            '00000000-0000-0000-0000-000000000001', false
        );
        RAISE EXCEPTION 'Expected Super Admin pastoral policy access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM public.set_pastoral_care_routes(
            '00000000-0000-0000-0000-000000000001',
            ARRAY[]::uuid[]
        );
        RAISE EXCEPTION 'Expected Super Admin route mutation to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM * FROM public.get_pastoral_care_routes('00000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'Expected Super Admin route roster to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM * FROM public.get_pastoral_care_route_roster();
        RAISE EXCEPTION 'Expected Super Admin Pastor candidate roster to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM * FROM public.get_pastoral_care_admin_policy('00000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'Expected Super Admin Pastoral Care policy reader to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Only the assigned active Pastor receives the exact request.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    BEGIN
        PERFORM * FROM public.get_pastoral_care_admin_policy('00000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'Expected ordinary member Pastoral Care policy access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    -- A missed scheduler window makes intake unavailable even when the
    -- stored church preference remains enabled.
    UPDATE public.pastoral_care_retention_scheduler_state
       SET last_successful_run_at = pg_catalog.clock_timestamp() - interval '49 hours'
     WHERE id = 1;
    SELECT * INTO v_policy FROM public.get_pastoral_care_intake_policy();
    IF v_policy.is_enabled IS TRUE THEN
        RAISE EXCEPTION 'Expired retention heartbeat did not disable the member intake view';
    END IF;
    BEGIN
        PERFORM public.submit_pastoral_care_request('home_visit', 'p2a-v1');
        RAISE EXCEPTION 'Expected stale retention heartbeat to block member submission';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    -- A successful scheduled run refreshes readiness, but a stale recovery
    -- run also disables the stored church preference so the Admin must opt in again.
    SELECT public.run_pastoral_care_retention_job() INTO v_count;
    IF current_setting('request.jwt.claim.role', true) IS DISTINCT FROM 'authenticated' THEN
        RAISE EXCEPTION 'The stale-recovery runner did not restore the caller role claim';
    END IF;
    SELECT * INTO v_policy FROM public.get_pastoral_care_intake_policy();
    IF v_policy.is_enabled IS TRUE THEN
        RAISE EXCEPTION 'Stale scheduler recovery silently re-enabled member intake';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    PERFORM public.set_pastoral_care_intake_policy(
        '00000000-0000-0000-0000-000000000001',
        true,
        'p2a-v1',
        'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
        30
    );
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    SELECT * INTO v_policy FROM public.get_pastoral_care_intake_policy();
    IF v_policy.is_enabled IS NOT TRUE
       OR v_policy.consent_version <> 'p2a-v1'
       OR v_policy.retention_days <> 30 THEN
        RAISE EXCEPTION 'Fresh retention heartbeat did not permit explicit Admin re-enable';
    END IF;
    v_request_one := public.submit_pastoral_care_request('home_visit', 'p2a-v1');
    SELECT retention_days_snapshot INTO v_retention_days
      FROM public.pastoral_care_requests
     WHERE id = v_request_one;
    IF v_retention_days <> 30 THEN
        RAISE EXCEPTION 'The original retention period was not snapshotted on submission';
    END IF;

    -- An Admin must bump the consent version when changing only the retention
    -- days, even if the wording of the notice remains unchanged.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    BEGIN
        PERFORM public.set_pastoral_care_intake_policy(
            '00000000-0000-0000-0000-000000000001',
            true,
            'p2a-v1',
            'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
            45
        );
        RAISE EXCEPTION 'Expected retention policy change without a new consent version to fail';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);

    -- Simulate a later valid policy revision at the storage boundary so the
    -- original open request proves it retains its own accepted 30-day period.
    UPDATE public.pastoral_care_intake_policies
       SET retention_days = 45
     WHERE church_id = '00000000-0000-0000-0000-000000000001';

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    SELECT count(*) INTO v_count
      FROM public.get_my_pastoral_care_requests()
     WHERE request_id = v_request_one AND can_withdraw IS TRUE;
    IF v_count <> 1 THEN RAISE EXCEPTION 'Requester cannot read their own new request'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);
    SELECT count(*) INTO v_count FROM public.get_my_pastoral_care_requests();
    IF v_count <> 0 THEN RAISE EXCEPTION 'Another member read a private pastoral-care request'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
    SELECT count(*) INTO v_count
      FROM public.get_my_pastoral_care_inbox()
     WHERE request_id = v_request_one
       AND category = 'home_visit'
       AND requester_name = 'Alpha Member One';
    IF v_count <> 1 THEN RAISE EXCEPTION 'Assigned Pastor did not receive the minimal request metadata'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.pastoral_care_requests WHERE id = v_request_one AND consent_text_snapshot LIKE 'By submitting this request%') THEN
        RAISE EXCEPTION 'The consent text was not snapshotted with the request';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', false);
    SELECT count(*) INTO v_count FROM public.get_my_pastoral_care_inbox();
    IF v_count <> 0 THEN RAISE EXCEPTION 'Unassigned Pastor received a pastoral-care request'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', false);
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_inbox();
        RAISE EXCEPTION 'Expected Deacon access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- A foreign-church Pastor or blocked Pastor cannot be configured as recipient.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    BEGIN
        PERFORM public.set_pastoral_care_routes(
            '00000000-0000-0000-0000-000000000001',
            ARRAY['10000000-0000-0000-0000-000000000007'::uuid]
        );
        RAISE EXCEPTION 'Expected cross-church Pastor route to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM public.set_pastoral_care_routes(
            '00000000-0000-0000-0000-000000000001',
            ARRAY['10000000-0000-0000-0000-000000000008'::uuid]
        );
        RAISE EXCEPTION 'Expected blocked Pastor route to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Consent version is checked server-side.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    BEGIN
        PERFORM public.submit_pastoral_care_request('home_visit', 'old-version');
        RAISE EXCEPTION 'Expected old consent version to be rejected';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;

    -- P2.2: only the assigned active Pastor can schedule an appointment or
    -- create/read restricted follow-up notes for this member's active request.
    v_request_two := public.submit_pastoral_care_request('bereavement_support', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
    v_appointment_id := public.schedule_my_pastoral_care_appointment(
        v_request_two,
        pg_catalog.clock_timestamp() + interval '70 minutes',
        30,
        'Africa/Kampala'
    );
    SELECT count(*) INTO v_appointment_count
      FROM public.get_my_pastoral_care_appointments()
     WHERE appointment_id = v_appointment_id
       AND can_update_status IS TRUE
       AND appointment_status = 'proposed';
    IF v_appointment_count <> 1 THEN
        RAISE EXCEPTION 'Assigned Pastor did not receive their proposed appointment';
    END IF;

    v_note_id := public.add_my_pastoral_care_follow_up_note(
        v_request_two,
        'next_step',
        'Call the member again after the Sunday service to confirm the visit plan.',
        v_appointment_id
    );
    SELECT count(*) INTO v_note_count
      FROM public.get_my_pastoral_care_follow_up_notes(v_request_two)
     WHERE note_id = v_note_id
       AND note_text LIKE 'Call the member again%';
    IF v_note_count <> 1 THEN
        RAISE EXCEPTION 'Assigned Pastor could not read their restricted follow-up note';
    END IF;

    -- A different Pastor in the same church is not assigned and cannot schedule or read notes.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', false);
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(v_request_two);
        RAISE EXCEPTION 'Expected unassigned Pastor note access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM public.schedule_my_pastoral_care_appointment(
            v_request_two, pg_catalog.clock_timestamp() + interval '3 hours', 30, 'Africa/Kampala'
        );
        RAISE EXCEPTION 'Expected unassigned Pastor appointment scheduling to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Deacons, Church Admins and platform Super Admins cannot read private follow-up notes.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000006', false);
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_appointments();
        RAISE EXCEPTION 'Expected Deacon appointment access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(v_request_two);
        RAISE EXCEPTION 'Expected Deacon note access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(v_request_two);
        RAISE EXCEPTION 'Expected Church Admin note access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', false);
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(v_request_two);
        RAISE EXCEPTION 'Expected platform Super Admin note access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Another member in the same church or a member in a foreign church cannot
    -- enumerate or respond to this appointment.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);
    SELECT count(*) INTO v_appointment_count
      FROM public.get_my_pastoral_care_appointments()
     WHERE appointment_id = v_appointment_id;
    IF v_appointment_count <> 0 THEN
        RAISE EXCEPTION 'Another member in the same church saw a private appointment';
    END IF;
    BEGIN
        PERFORM public.respond_to_my_pastoral_care_appointment(v_appointment_id, 'confirm');
        RAISE EXCEPTION 'Expected another member appointment response to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000009', false);
    SELECT count(*) INTO v_appointment_count
      FROM public.get_my_pastoral_care_appointments();
    IF v_appointment_count <> 0 THEN
        RAISE EXCEPTION 'Foreign-church member saw an appointment';
    END IF;

    -- Requester can see only their own proposed time and can confirm or decline it.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    SELECT count(*) INTO v_appointment_count
      FROM public.get_my_pastoral_care_appointments()
     WHERE appointment_id = v_appointment_id
       AND can_respond IS TRUE
       AND appointment_status = 'proposed';
    IF v_appointment_count <> 1 THEN
        RAISE EXCEPTION 'Requester could not review their proposed appointment';
    END IF;
    BEGIN
        PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(v_request_two);
        RAISE EXCEPTION 'Expected requester note access to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    PERFORM public.respond_to_my_pastoral_care_appointment(v_appointment_id, 'confirm');

    -- A confirmed appointment can be completed only after its scheduled time.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
    BEGIN
        PERFORM public.update_my_pastoral_care_appointment_status(v_appointment_id, 'completed');
        RAISE EXCEPTION 'Expected early appointment completion to be denied';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;

    -- Force only the one-hour reminders due in this disposable fixture; the
    -- 24-hour reminders are skipped because the appointment was booked at short notice.
    UPDATE public.pastoral_care_appointment_reminders
       SET due_at = pg_catalog.clock_timestamp() - interval '1 second'
     WHERE appointment_id = v_appointment_id
       AND reminder_minutes = 60
       AND status = 'queued';
    SELECT public.run_pastoral_care_appointment_reminder_job() INTO v_reminders_sent;
    IF v_reminders_sent <> 2 THEN
        RAISE EXCEPTION 'Expected exactly two generic one-hour reminders to be sent, got %', v_reminders_sent;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_appointment_reminders
         WHERE appointment_id = v_appointment_id
           AND reminder_minutes = 1440
           AND status <> 'skipped'
    ) THEN
        RAISE EXCEPTION 'A late 24-hour reminder was not skipped for a short-notice appointment';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.notifications
         WHERE church_id = '00000000-0000-0000-0000-000000000001'
           AND type = 'pastoral_care'
           AND (message ILIKE '%follow-up note%' OR message ILIKE '%Call the member again%' OR message ILIKE '%home_visit%')
    ) THEN
        RAISE EXCEPTION 'Pastoral Care notification exposed request category or private note text';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.notifications
         WHERE user_id = '10000000-0000-0000-0000-000000000002'
           AND title = 'Pastoral Care appointment reminder'
           AND message = 'You have a Pastoral Care appointment coming up. Sign in to review the time and details.'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.notifications
         WHERE user_id = '10000000-0000-0000-0000-000000000004'
           AND title = 'Pastoral Care appointment reminder'
    ) THEN
        RAISE EXCEPTION 'The reminder worker did not notify both authorized appointment participants';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_workflow_events
         WHERE request_id = v_request_two
           AND appointment_id = v_appointment_id
           AND event_type = 'note_added'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_workflow_events
         WHERE request_id = v_request_two
           AND appointment_id = v_appointment_id
           AND event_type = 'reminder_sent'
    ) THEN
        RAISE EXCEPTION 'P2.2 metadata-only appointment or note audit events are missing';
    END IF;

    -- No application API role can access the private tables or execute the
    -- database-owner-only reminder worker directly.
    IF has_table_privilege('authenticated', 'public.pastoral_care_appointments', 'SELECT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_follow_up_notes', 'SELECT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_appointment_reminders', 'SELECT')
       OR has_table_privilege('service_role', 'public.pastoral_care_follow_up_notes', 'SELECT')
       OR has_function_privilege('authenticated', 'public.run_pastoral_care_appointment_reminder_job()', 'EXECUTE')
       OR has_function_privilege('service_role', 'public.run_pastoral_care_appointment_reminder_job()', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.schedule_my_pastoral_care_appointment(uuid,timestamptz,integer,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.schedule_my_pastoral_care_appointment(uuid,timestamptz,integer,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P2.2 direct-table or RPC grants are not narrowly scoped';
    END IF;
    IF pg_get_userbyid((SELECT proowner FROM pg_proc WHERE oid='public.run_pastoral_care_appointment_reminder_job()'::regprocedure)) <> 'postgres' THEN
        RAISE EXCEPTION 'P2.2 reminder worker is not owned by postgres';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM cron.job
         WHERE jobname = 'believersmeet-pastoral-care-appointment-reminders'
           AND schedule = '*/15 * * * *'
    ) THEN
        RAISE EXCEPTION 'P2.2 15-minute appointment reminder Cron job was not registered';
    END IF;
    IF (SELECT count(*) FROM public.pastoral_care_appointments WHERE request_id = v_request_two) <> 1
       OR (SELECT count(*) FROM public.pastoral_care_follow_up_notes WHERE request_id = v_request_two) <> 1 THEN
        RAISE EXCEPTION 'P2.2 parent case did not retain its child appointment and follow-up note';
    END IF;

    -- A member may not withdraw a different member's request.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);
    BEGIN
        PERFORM public.withdraw_my_pastoral_care_request(v_request_two);
        RAISE EXCEPTION 'Expected another member withdrawal to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Assigned Pastor can mark contacted and close; retention is set from policy.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);
    SELECT assignment_id INTO v_assignment
      FROM public.get_my_pastoral_care_inbox()
     WHERE request_id = v_request_one;
    IF v_assignment IS NULL THEN RAISE EXCEPTION 'Expected exact assignment id'; END IF;
    PERFORM public.update_my_pastoral_care_assignment_status(v_assignment, 'contacted');
    PERFORM public.update_my_pastoral_care_assignment_status(v_assignment, 'closed');

    SELECT r.status, r.retention_expires_at, r.retention_days_snapshot
      INTO v_status, v_retention, v_retention_days
      FROM public.pastoral_care_requests AS r
     WHERE r.id = v_request_one;
    IF v_status <> 'closed'
       OR v_retention_days <> 30
       OR v_retention <= pg_catalog.clock_timestamp() + interval '29 days'
       OR v_retention >= pg_catalog.clock_timestamp() + interval '31 days' THEN
        RAISE EXCEPTION 'Closing a request did not use its original 30-day retention snapshot';
    END IF;

    UPDATE public.pastoral_care_intake_policies
       SET retention_days = 30
     WHERE church_id = '00000000-0000-0000-0000-000000000001';

    -- Requester can withdraw only their own open request.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    PERFORM public.withdraw_my_pastoral_care_request(v_request_two);
    SELECT r.status, r.retention_expires_at, r.retention_days_snapshot
      INTO v_status, v_retention, v_retention_days
      FROM public.pastoral_care_requests AS r
     WHERE r.id = v_request_two;
    IF v_status <> 'withdrawn'
       OR v_retention_days <> 45
       OR v_retention <= pg_catalog.clock_timestamp() + interval '44 days'
       OR v_retention >= pg_catalog.clock_timestamp() + interval '46 days' THEN
        RAISE EXCEPTION 'Requester withdrawal did not use its original 45-day retention snapshot';
    END IF;

    -- Role demotion immediately closes active routes and assignments.
    v_request_three := public.submit_pastoral_care_request('practical_support', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    UPDATE public.profiles SET role = 'member'
     WHERE id = '10000000-0000-0000-0000-000000000004';
    SELECT a.assignment_status INTO v_status
      FROM public.pastoral_care_assignments AS a
     WHERE a.request_id = v_request_three
       AND a.recipient_profile_id = '10000000-0000-0000-0000-000000000004';
    IF v_status <> 'closed' THEN RAISE EXCEPTION 'Pastor demotion did not close assignments'; END IF;
    IF public.can_view_assigned_pastoral_care_request(v_request_three) IS TRUE THEN
        RAISE EXCEPTION 'Demoted Pastor retained case access';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_intake_policies
         WHERE church_id = '00000000-0000-0000-0000-000000000001'
           AND is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Losing the final eligible Pastor did not disable intake';
    END IF;

    -- Re-route to a different active Pastor; old assignment is revoked and a
    -- new exact assignment is created for the still-open request.
    UPDATE public.profiles SET role = 'pastor'
     WHERE id = '10000000-0000-0000-0000-000000000004';
    PERFORM public.set_pastoral_care_routes(
        '00000000-0000-0000-0000-000000000001',
        ARRAY['10000000-0000-0000-0000-000000000005'::uuid]
    );
    -- Service availability is restored only after an Admin explicitly enables
    -- the policy again with the saved consent text and retention period.
    PERFORM public.set_pastoral_care_intake_policy(
        '00000000-0000-0000-0000-000000000001',
        true,
        'p2a-v1',
        'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
        30
    );
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000005', false);
    SELECT count(*) INTO v_count
      FROM public.get_my_pastoral_care_inbox()
     WHERE request_id = v_request_three;
    IF v_count <> 1 THEN RAISE EXCEPTION 'Newly assigned Pastor did not receive the open request'; END IF;

    -- Leaving or being blocked from the requester church closes their active cases
    -- and sets the configured retention expiry.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);
    v_request_four := public.submit_pastoral_care_request('pastoral_follow_up', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    UPDATE public.profiles
       SET church_id = '00000000-0000-0000-0000-000000000002'
     WHERE id = '10000000-0000-0000-0000-000000000003';
    SELECT r.status, r.retention_expires_at
      INTO v_status, v_retention
      FROM public.pastoral_care_requests AS r
     WHERE r.id = v_request_four;
    IF v_status <> 'closed' OR v_retention <= pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Requester church change did not close and retain the case';
    END IF;

    -- Blocking a requester closes their open request and starts retention.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000010', false);
    v_request_three := public.submit_pastoral_care_request('bereavement_support', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    UPDATE public.profiles
       SET is_blocked = true
     WHERE id = '10000000-0000-0000-0000-000000000010';
    SELECT r.status, r.retention_expires_at
      INTO v_status, v_retention
      FROM public.pastoral_care_requests AS r
     WHERE r.id = v_request_three;
    IF v_status <> 'closed' OR v_retention <= pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Blocked requester case was not closed for retention';
    END IF;
    UPDATE public.profiles
       SET is_blocked = false
     WHERE id = '10000000-0000-0000-0000-000000000010';

    -- Account deletion anonymizes and closes open requests instead of leaving
    -- them visible to a former church Pastor or losing retention enforcement.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);
    v_request_four := public.submit_pastoral_care_request('practical_support', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    DELETE FROM public.profiles
     WHERE id = '10000000-0000-0000-0000-000000000002';
    SELECT r.status, r.requester_profile_id, r.retention_expires_at
      INTO v_status, v_requester, v_retention
      FROM public.pastoral_care_requests AS r
     WHERE r.id = v_request_four;
    IF v_status <> 'closed' OR v_requester IS NOT NULL OR v_retention <= pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Profile deletion did not anonymize and close the request';
    END IF;

    -- Deleting a Pastor revokes their route and closes their assignments
    -- before profile foreign-key cascades; metadata audit remains.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000010', false);
    v_request_four := public.submit_pastoral_care_request('home_visit', 'p2a-v1');
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    DELETE FROM public.profiles
     WHERE id = '10000000-0000-0000-0000-000000000005';
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_assignments
         WHERE request_id = v_request_four
           AND assignment_status IN ('assigned', 'contacted')
    ) THEN
        RAISE EXCEPTION 'Deleted Pastor retained an active assignment';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_events
         WHERE request_id = v_request_four AND event_type = 'closed'
    ) THEN
        RAISE EXCEPTION 'Deleted Pastor assignment closure was not audited';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_route_audit
         WHERE recipient_profile_id = '10000000-0000-0000-0000-000000000005'
           AND action = 'removed'
    ) THEN
        RAISE EXCEPTION 'Deleted Pastor route removal was not audited';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_intake_policies
         WHERE church_id = '00000000-0000-0000-0000-000000000001'
           AND is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Deleting the final eligible Pastor did not disable intake';
    END IF;

    -- Route removal leaves no Pastor able to read the request.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    PERFORM public.set_pastoral_care_routes(
        '00000000-0000-0000-0000-000000000001',
        ARRAY[]::uuid[]
    );
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_intake_policies
         WHERE church_id = '00000000-0000-0000-0000-000000000001'
           AND is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Removing the final Pastor route did not disable intake';
    END IF;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000010', false);
    BEGIN
        PERFORM public.submit_pastoral_care_request('pastoral_follow_up', 'p2a-v1');
        RAISE EXCEPTION 'Expected submission without a route to fail';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    -- Turning intake off blocks new submissions but retains the saved retention
    -- values so existing cases can still close and expire safely.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    PERFORM public.set_pastoral_care_intake_policy(
        '00000000-0000-0000-0000-000000000001', false
    );
    SELECT * INTO v_policy FROM public.pastoral_care_intake_policies
     WHERE church_id = '00000000-0000-0000-0000-000000000001';
    IF v_policy.is_enabled IS TRUE OR v_policy.retention_days <> 30 THEN
        RAISE EXCEPTION 'Disabling intake must preserve the existing retention policy';
    END IF;

    -- Explicitly verify no direct PostgREST table privileges exist.
    IF has_table_privilege('authenticated', 'public.pastoral_care_requests', 'SELECT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_requests', 'INSERT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_requests', 'UPDATE')
       OR has_table_privilege('authenticated', 'public.pastoral_care_requests', 'DELETE')
       OR has_table_privilege('authenticated', 'public.pastoral_care_assignments', 'SELECT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_events', 'SELECT') THEN
        RAISE EXCEPTION 'Authenticated users have direct pastoral-care table privileges';
    END IF;

    IF NOT has_function_privilege('authenticated', 'public.submit_pastoral_care_request(text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.purge_expired_pastoral_care_requests(integer)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.can_view_assigned_pastoral_care_request(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.set_pastoral_care_retention_scheduler_configured(boolean)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.is_pastoral_care_retention_ready()', 'EXECUTE')
       OR NOT has_function_privilege('service_role', 'public.set_pastoral_care_retention_scheduler_configured(boolean)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.run_pastoral_care_retention_job()', 'EXECUTE')
       OR has_function_privilege('service_role', 'public.run_pastoral_care_retention_job()', 'EXECUTE')
       OR has_table_privilege('authenticated', 'public.pastoral_care_retention_scheduler_state', 'SELECT')
       OR has_table_privilege('authenticated', 'public.pastoral_care_retention_scheduler_state', 'UPDATE') THEN
        RAISE EXCEPTION 'RPC execute grants are not narrowly scoped';
    END IF;

    -- Restore a real, enabled configuration so disabling the trusted scheduler
    -- proves that the central gate forces all churches closed.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
    PERFORM public.set_pastoral_care_routes(
        '00000000-0000-0000-0000-000000000001',
        ARRAY['10000000-0000-0000-0000-000000000004'::uuid]
    );
    PERFORM public.set_pastoral_care_intake_policy(
        '00000000-0000-0000-0000-000000000001',
        true,
        'p2a-v1',
        'By submitting this request, you ask your church pastoral team to contact you about this category of support. Your request category and account name are shared only with appointed Pastors assigned by your church. You may withdraw an open request. Do not use this form for emergencies, counselling details, medical information, child matters or safeguarding disclosures.',
        30
    );

    -- The retention purge is service-role only and preserves metadata-only audit.
    UPDATE public.pastoral_care_requests
       SET retention_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
     WHERE id = v_request_one;
    PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', false);
    BEGIN
        PERFORM public.purge_expired_pastoral_care_requests(10);
        RAISE EXCEPTION 'Expected authenticated retention purge to be denied';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', false);
    SELECT public.purge_expired_pastoral_care_requests(10) INTO v_count;
    IF v_count <> 1 THEN RAISE EXCEPTION 'Expected one expired request to be purged, got %', v_count; END IF;
    IF EXISTS (SELECT 1 FROM public.pastoral_care_requests WHERE id = v_request_one) THEN
        RAISE EXCEPTION 'Expired request was not deleted';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.pastoral_care_events
         WHERE request_id = v_request_one AND event_type = 'purged'
    ) THEN
        RAISE EXCEPTION 'Metadata-only purge audit event was not preserved';
    END IF;

    -- If the trusted scheduler is removed, every church intake is disabled
    -- and no subsequent submission can get through the readiness gate.
    PERFORM public.set_pastoral_care_retention_scheduler_configured(false);
    IF EXISTS (
        SELECT 1 FROM public.pastoral_care_intake_policies
         WHERE is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Disabling the retention scheduler did not fail closed';
    END IF;
    PERFORM pg_catalog.set_config('request.jwt.claim.role', 'authenticated', false);
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000010', false);
    BEGIN
        PERFORM public.submit_pastoral_care_request('home_visit', 'p2a-v1');
        RAISE EXCEPTION 'Expected disabled retention scheduler to prevent intake';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END
$test$;

ROLLBACK;
