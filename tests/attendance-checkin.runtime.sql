\set ON_ERROR_STOP on

-- Disposable PostgreSQL 17 acceptance fixture only. Never run against Supabase Staging or Production.
-- The attendance RPC/helper definitions below are copied from the historical attendance source
-- migrations (20261213190000 and 20261213220000) for isolated contract testing. This fixture does
-- not replay, repair, or mutate any shared database schema.

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'CREATE ROLE anon NOLOGIN';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'CREATE ROLE authenticated NOLOGIN';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
        EXECUTE 'CREATE ROLE service_role NOLOGIN';
    END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text NOT NULL UNIQUE
);

CREATE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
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
    display_name text,
    full_name text
);

CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    leader_user_id uuid,
    group_admin_user_id uuid,
    created_by uuid
);

CREATE TABLE public.group_members (
    group_id uuid NOT NULL REFERENCES public.groups(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    status text NOT NULL,
    PRIMARY KEY (group_id, user_id)
);

CREATE TABLE private.church_attendance_sessions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    group_id uuid REFERENCES public.groups(id),
    session_type text NOT NULL CHECK (session_type IN ('church_service','small_group')),
    title text NOT NULL,
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    checkin_opens_at timestamptz NOT NULL,
    checkin_closes_at timestamptz NOT NULL,
    status text NOT NULL DEFAULT 'scheduled'
        CHECK (status IN ('scheduled','open','closed','cancelled')),
    visitor_count integer NOT NULL DEFAULT 0 CHECK (visitor_count BETWEEN 0 AND 10000),
    checkin_code_hash text,
    checkin_code_expires_at timestamptz,
    created_by uuid,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT attendance_session_type_group_chk CHECK (
        (session_type='church_service' AND group_id IS NULL)
        OR (session_type='small_group' AND group_id IS NOT NULL)
    ),
    CONSTRAINT attendance_session_times_chk CHECK (
        ends_at > starts_at
        AND checkin_opens_at < checkin_closes_at
        AND checkin_closes_at >= ends_at
    )
);

CREATE TABLE private.church_attendance_records (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    session_id uuid NOT NULL REFERENCES private.church_attendance_sessions(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    profile_id uuid REFERENCES public.profiles(id),
    attendance_status text NOT NULL CHECK (attendance_status IN ('present','late','excused','absent')),
    checkin_method text NOT NULL DEFAULT 'manual' CHECK (checkin_method IN ('manual','qr')),
    marked_by uuid,
    marked_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (session_id, profile_id)
);

CREATE TABLE private.church_attendance_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    session_id uuid REFERENCES private.church_attendance_sessions(id),
    record_id uuid REFERENCES private.church_attendance_records(id),
    target_profile_id uuid REFERENCES public.profiles(id),
    actor_user_id uuid REFERENCES auth.users(id),
    action text NOT NULL CHECK (action IN (
        'session_opened','session_closed','session_cancelled','attendance_marked',
        'attendance_corrected','visitor_count_changed','checkin_code_issued'
    )),
    previous_value jsonb,
    new_value jsonb,
    reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE private.church_attendance_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.church_attendance_sessions FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.church_attendance_records FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.church_attendance_audit_log FROM PUBLIC, anon, authenticated, service_role;

-- Minimal server-side authorization dependencies matching the attendance RPC contract.
CREATE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT false;
$function$;

CREATE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id = auth.uid()
           AND p.church_id = p_church_id
           AND p.role = 'church_admin'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
    );
$function$;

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
    SELECT p_as_of IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.churches c
         WHERE c.id = p_church_id AND c.status = 'approved'
    );
$function$;

-- Exact hardened authorization helper from the existing attendance source migration.
CREATE OR REPLACE FUNCTION private.can_manage_attendance(
    p_church_id uuid,
    p_group_id uuid,
    p_session_type text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_church_id uuid;
    v_actor_role text;
    v_actor_status text;
    v_actor_blocked boolean;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RETURN false;
    END IF;

    IF p_session_type NOT IN ('church_service','small_group')
       OR (p_session_type='church_service' AND p_group_id IS NOT NULL)
       OR (p_session_type='small_group' AND p_group_id IS NULL) THEN
        RETURN false;
    END IF;

    IF p_group_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.groups g
         WHERE g.id=p_group_id AND g.church_id=p_church_id
    ) THEN
        RETURN false;
    END IF;

    IF public.is_super_admin() THEN
        RETURN EXISTS (
            SELECT 1 FROM public.churches c
             WHERE c.id=p_church_id AND c.status='approved'
        );
    END IF;

    SELECT p.church_id,p.role,p.status,COALESCE(p.is_blocked,false)
      INTO v_actor_church_id,v_actor_role,v_actor_status,v_actor_blocked
      FROM public.profiles p
     WHERE p.id=v_actor_id;

    IF NOT FOUND
       OR v_actor_church_id IS DISTINCT FROM p_church_id
       OR v_actor_status IS DISTINCT FROM 'active'
       OR v_actor_blocked IS TRUE
       OR NOT EXISTS (
            SELECT 1 FROM public.churches c
             WHERE c.id=p_church_id AND c.status='approved'
       )
       OR NOT private.church_has_subscription_entitlement(
            p_church_id,pg_catalog.statement_timestamp()
       ) THEN
        RETURN false;
    END IF;

    IF public.can_manage_church_content(p_church_id) THEN
        RETURN true;
    END IF;

    IF p_group_id IS NULL AND p_session_type='church_service' AND v_actor_role='pastor' THEN
        RETURN true;
    END IF;

    IF p_group_id IS NOT NULL AND p_session_type='small_group' THEN
        RETURN EXISTS (
            SELECT 1 FROM public.groups g
             WHERE g.id=p_group_id
               AND g.church_id=p_church_id
               AND (g.leader_user_id=v_actor_id
                    OR g.group_admin_user_id=v_actor_id
                    OR g.created_by=v_actor_id)
        );
    END IF;

    RETURN false;
END;
$function$;

-- Exact hardened member/session eligibility helper from the group-scope source migration.
CREATE OR REPLACE FUNCTION private.attendance_profile_in_session(
    p_session_id uuid,
    p_profile_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
    IF p_session_id IS NULL OR p_profile_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT s.* INTO v_session
      FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    IF v_session.group_id IS NULL THEN
        RETURN v_session.session_type='church_service'
        AND EXISTS (
            SELECT 1 FROM public.profiles p
             WHERE p.id=p_profile_id
               AND p.church_id=v_session.church_id
               AND p.status='active'
               AND COALESCE(p.is_blocked,false)=false
        );
    END IF;

    IF v_session.session_type IS DISTINCT FROM 'small_group'
       OR NOT EXISTS (
            SELECT 1 FROM public.groups g
             WHERE g.id=v_session.group_id
               AND g.church_id=v_session.church_id
       ) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM public.profiles p
         WHERE p.id=p_profile_id
           AND p.church_id=v_session.church_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
           AND (
               EXISTS (
                   SELECT 1 FROM public.group_members gm
                    WHERE gm.group_id=v_session.group_id
                      AND gm.user_id=p.id
                      AND gm.status='approved'
               )
               OR EXISTS (
                   SELECT 1 FROM public.groups g
                    WHERE g.id=v_session.group_id
                      AND g.church_id=v_session.church_id
                      AND p.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
               )
           )
    );
END;
$function$;

-- Attendance RPC definitions copied from the historical attendance source migration.
CREATE OR REPLACE FUNCTION public.attendance_mark_member(
    p_session_id uuid,
    p_profile_id uuid,
    p_status text,
    p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_session private.church_attendance_sessions%ROWTYPE;
    v_existing private.church_attendance_records%ROWTYPE;
    v_record_id uuid;
    v_has_existing boolean := false;
    v_previous jsonb;
    v_new jsonb;
    v_reason text:=NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'');
BEGIN
    SELECT s.* INTO v_session
      FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
        RAISE EXCEPTION 'You are not authorized to mark this attendance session.' USING ERRCODE='42501';
    END IF;

    IF p_profile_id IS NULL
       OR p_status NOT IN ('present','late','excused','absent')
       OR NOT private.attendance_profile_in_session(p_session_id,p_profile_id) THEN
        RAISE EXCEPTION 'Choose an active member belonging to this service or group.' USING ERRCODE='22023';
    END IF;

    SELECT r.* INTO v_existing
      FROM private.church_attendance_records r
     WHERE r.session_id=p_session_id AND r.profile_id=p_profile_id
     FOR UPDATE;
    v_has_existing := FOUND;

    IF v_has_existing AND v_existing.attendance_status=p_status THEN
        RETURN;
    END IF;

    IF v_has_existing AND (v_reason IS NULL OR pg_catalog.length(v_reason)<8 OR pg_catalog.length(v_reason)>500) THEN
        RAISE EXCEPTION 'Provide an 8 to 500 character reason when correcting a saved attendance record.' USING ERRCODE='22023';
    END IF;

    IF v_has_existing THEN
        v_previous:=pg_catalog.jsonb_build_object(
            'attendance_status',v_existing.attendance_status,
            'checkin_method',v_existing.checkin_method
        );
    END IF;

    INSERT INTO private.church_attendance_records(
        session_id,church_id,profile_id,attendance_status,checkin_method,marked_by,marked_at,updated_at
    )
    VALUES(
        p_session_id,v_session.church_id,p_profile_id,p_status,'manual',v_actor,
        pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()
    )
    ON CONFLICT(session_id,profile_id) DO UPDATE
       SET attendance_status=EXCLUDED.attendance_status,
           checkin_method='manual',
           marked_by=EXCLUDED.marked_by,
           marked_at=EXCLUDED.marked_at,
           updated_at=pg_catalog.clock_timestamp()
    RETURNING id INTO v_record_id;

    v_new:=pg_catalog.jsonb_build_object('attendance_status',p_status,'checkin_method','manual');
    INSERT INTO private.church_attendance_audit_log(
        church_id,session_id,record_id,target_profile_id,actor_user_id,action,
        previous_value,new_value,reason
    )
    VALUES(
        v_session.church_id,p_session_id,v_record_id,p_profile_id,v_actor,
        CASE WHEN v_previous IS NULL THEN 'attendance_marked' ELSE 'attendance_corrected' END,
        v_previous,v_new,v_reason
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_set_visitor_count(
    p_session_id uuid,
    p_visitor_count integer,
    p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_session private.church_attendance_sessions%ROWTYPE;
    v_reason text:=NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'');
BEGIN
    SELECT s.* INTO v_session FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
        RAISE EXCEPTION 'You are not authorized to update this session.' USING ERRCODE='42501';
    END IF;

    IF p_visitor_count IS NULL OR p_visitor_count NOT BETWEEN 0 AND 10000
       OR v_reason IS NULL OR pg_catalog.length(v_reason)<8 OR pg_catalog.length(v_reason)>500 THEN
        RAISE EXCEPTION 'Enter a visitor count from 0 to 10,000 and an 8 to 500 character reason.' USING ERRCODE='22023';
    END IF;

    IF v_session.visitor_count=p_visitor_count THEN
        RETURN;
    END IF;

    UPDATE private.church_attendance_sessions
       SET visitor_count=p_visitor_count,updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_session_id;

    INSERT INTO private.church_attendance_audit_log(
        church_id,session_id,actor_user_id,action,previous_value,new_value,reason
    )
    VALUES(
        v_session.church_id,p_session_id,v_actor,'visitor_count_changed',
        pg_catalog.jsonb_build_object('visitor_count',v_session.visitor_count),
        pg_catalog.jsonb_build_object('visitor_count',p_visitor_count),v_reason
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_set_session_status(
    p_session_id uuid,
    p_new_status text,
    p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_session private.church_attendance_sessions%ROWTYPE;
    v_reason text:=NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'');
    v_action text;
BEGIN
    SELECT s.* INTO v_session FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
        RAISE EXCEPTION 'You are not authorized to update this session.' USING ERRCODE='42501';
    END IF;

    IF p_new_status NOT IN ('open','closed','cancelled')
       OR (p_new_status='open' AND v_session.status NOT IN ('scheduled','closed'))
       OR (p_new_status='closed' AND v_session.status NOT IN ('open','scheduled'))
       OR (p_new_status='cancelled' AND v_session.status NOT IN ('scheduled','open')) THEN
        RAISE EXCEPTION 'This session cannot be moved to the selected status.' USING ERRCODE='22023';
    END IF;

    IF p_new_status='cancelled' AND (v_reason IS NULL OR pg_catalog.length(v_reason)<8 OR pg_catalog.length(v_reason)>500) THEN
        RAISE EXCEPTION 'Provide an 8 to 500 character cancellation reason.' USING ERRCODE='22023';
    END IF;

    IF p_new_status=v_session.status THEN RETURN; END IF;

    v_action:=CASE p_new_status
        WHEN 'open' THEN 'session_opened'
        WHEN 'closed' THEN 'session_closed'
        ELSE 'session_cancelled'
    END;

    UPDATE private.church_attendance_sessions
       SET status=p_new_status,
           checkin_code_hash=CASE WHEN p_new_status='closed' OR p_new_status='cancelled' THEN NULL ELSE checkin_code_hash END,
           checkin_code_expires_at=CASE WHEN p_new_status='closed' OR p_new_status='cancelled' THEN NULL ELSE checkin_code_expires_at END,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_session_id;

    INSERT INTO private.church_attendance_audit_log(
        church_id,session_id,actor_user_id,action,previous_value,new_value,reason
    )
    VALUES(
        v_session.church_id,p_session_id,v_actor,v_action,
        pg_catalog.jsonb_build_object('status',v_session.status),
        pg_catalog.jsonb_build_object('status',p_new_status),v_reason
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_issue_checkin_code(
    p_session_id uuid
)
RETURNS TABLE(checkin_code text,checkin_url_path text,expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_session private.church_attendance_sessions%ROWTYPE;
    v_code text;
BEGIN
    SELECT s.* INTO v_session FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
        RAISE EXCEPTION 'You are not authorized to issue a check-in code.' USING ERRCODE='42501';
    END IF;

    IF v_session.status<>'open' OR v_session.checkin_closes_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Open the session during its check-in window before issuing a code.' USING ERRCODE='55000';
    END IF;

    v_code:=pg_catalog.encode(extensions.gen_random_bytes(12),'hex');

    UPDATE private.church_attendance_sessions
       SET checkin_code_hash=pg_catalog.encode(extensions.digest(v_code,'sha256'),'hex'),
           checkin_code_expires_at=checkin_closes_at,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_session_id;

    INSERT INTO private.church_attendance_audit_log(
        church_id,session_id,actor_user_id,action,new_value,reason
    )
    VALUES(
        v_session.church_id,p_session_id,v_actor,'checkin_code_issued',
        pg_catalog.jsonb_build_object('expires_at',v_session.checkin_closes_at),
        'Issued a new time-limited member check-in code'
    );

    RETURN QUERY SELECT v_code,
        '/attendance.html?session='||p_session_id::text||'&code='||v_code,
        v_session.checkin_closes_at;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_self_checkin(
    p_session_id uuid,
    p_checkin_code text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_profile public.profiles%ROWTYPE;
    v_session private.church_attendance_sessions%ROWTYPE;
    v_record_id uuid;
    v_marked_at timestamptz;
    v_rows integer;
BEGIN
    IF v_actor IS NULL OR p_session_id IS NULL
       OR p_checkin_code !~ '^[a-f0-9]{24}$' THEN
        RAISE EXCEPTION 'A valid sign-in, session and check-in code are required.' USING ERRCODE='42501';
    END IF;

    SELECT s.* INTO v_session FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id FOR UPDATE;

    IF NOT FOUND OR v_session.status<>'open'
       OR v_session.checkin_code_hash IS NULL
       OR v_session.checkin_code_expires_at IS NULL
       OR v_session.checkin_code_expires_at<=pg_catalog.clock_timestamp()
       OR v_session.checkin_opens_at>pg_catalog.clock_timestamp()
       OR v_session.checkin_closes_at<pg_catalog.clock_timestamp()
       OR v_session.checkin_code_hash IS DISTINCT FROM pg_catalog.encode(extensions.digest(p_checkin_code,'sha256'),'hex') THEN
        RAISE EXCEPTION 'This check-in code is invalid, expired or outside the session check-in window.' USING ERRCODE='22023';
    END IF;

    SELECT p.* INTO v_profile
      FROM public.profiles p
     WHERE p.id=v_actor
       AND p.church_id=v_session.church_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,false)=false;

    IF NOT FOUND OR NOT private.attendance_profile_in_session(p_session_id,v_actor) THEN
        RAISE EXCEPTION 'Your active account is not on this church or group attendance roster.' USING ERRCODE='42501';
    END IF;

    INSERT INTO private.church_attendance_records(
        session_id,church_id,profile_id,attendance_status,checkin_method,marked_by,marked_at,updated_at
    )
    VALUES(
        p_session_id,v_session.church_id,v_actor,'present','qr',v_actor,
        pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()
    )
    ON CONFLICT(session_id,profile_id) DO NOTHING
    RETURNING id,marked_at INTO v_record_id,v_marked_at;

    GET DIAGNOSTICS v_rows=ROW_COUNT;

    IF v_rows=0 THEN
        RETURN pg_catalog.jsonb_build_object(
            'status','already_checked_in','session_id',p_session_id,
            'title',v_session.title,'starts_at',v_session.starts_at
        );
    END IF;

    INSERT INTO private.church_attendance_audit_log(
        church_id,session_id,record_id,target_profile_id,actor_user_id,
        action,new_value,reason
    )
    VALUES(
        v_session.church_id,p_session_id,v_record_id,v_actor,v_actor,
        'attendance_marked',
        pg_catalog.jsonb_build_object('attendance_status','present','checkin_method','qr'),
        'Member self check-in using the session code'
    );

    RETURN pg_catalog.jsonb_build_object(
        'status','checked_in','session_id',p_session_id,
        'title',v_session.title,'starts_at',v_session.starts_at,
        'checked_in_at',v_marked_at
    );
END;
$function$;

-- Apply the forward-only cancelled-session guard so this runtime suite exercises the candidate migration.
\\i supabase/migrations/20261217100000_reject_cancelled_attendance_mutations.sql

-- Explicit least-privilege function ACLs: only authenticated users call public RPCs.
REVOKE ALL ON FUNCTION private.can_manage_attendance(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.attendance_profile_in_session(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.is_super_admin() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.can_manage_church_content(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_set_session_status(uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_issue_checkin_code(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_self_checkin(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_session_status(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_issue_checkin_code(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_self_checkin(uuid,text) TO authenticated;

-- Fixed fixtures: two churches, church managers, active/inactive/blocked members and two groups.
INSERT INTO public.churches(id,name,status) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Church Alpha','approved'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Church Beta','approved');

INSERT INTO auth.users(id,email) VALUES
 ('11111111-1111-4111-8111-111111111111','admin-alpha@example.test'),
 ('22222222-2222-4222-8222-222222222222','member-alpha@example.test'),
 ('33333333-3333-4333-8333-333333333333','blocked-alpha@example.test'),
 ('44444444-4444-4444-8444-444444444444','inactive-alpha@example.test'),
 ('55555555-5555-4555-8555-555555555555','member-beta@example.test'),
 ('66666666-6666-4666-8666-666666666666','other-alpha@example.test'),
 ('77777777-7777-4777-8777-777777777777','group-member-alpha@example.test'),
 ('88888888-8888-4888-8888-888888888888','unassigned-alpha@example.test'),
 ('99999999-9999-4999-8999-999999999999','admin-beta@example.test');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,display_name) VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','church_admin','active',false,'Alpha Admin'),
 ('22222222-2222-4222-8222-222222222222','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,'Alpha Member'),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',true,'Blocked Member'),
 ('44444444-4444-4444-8444-444444444444','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','inactive',false,'Inactive Member'),
 ('55555555-5555-4555-8555-555555555555','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','member','active',false,'Beta Member'),
 ('66666666-6666-4666-8666-666666666666','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,'Other Alpha Member'),
 ('77777777-7777-4777-8777-777777777777','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,'Group Member'),
 ('88888888-8888-4888-8888-888888888888','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,'Unassigned Alpha'),
 ('99999999-9999-4999-8999-999999999999','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','church_admin','active',false,'Beta Admin');

INSERT INTO public.groups(id,church_id,leader_user_id,group_admin_user_id,created_by) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','11111111-1111-4111-8111-111111111111',NULL,'11111111-1111-4111-8111-111111111111'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','99999999-9999-4999-8999-999999999999',NULL,'99999999-9999-4999-8999-999999999999');
INSERT INTO public.group_members(group_id,user_id,status) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','77777777-7777-4777-8777-777777777777','approved');

INSERT INTO private.church_attendance_sessions(
 id,church_id,group_id,session_type,title,starts_at,ends_at,checkin_opens_at,checkin_closes_at,status
) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,'church_service','Alpha Sunday Service',
  pg_catalog.clock_timestamp()-interval '30 minutes',pg_catalog.clock_timestamp()+interval '30 minutes',
  pg_catalog.clock_timestamp()-interval '60 minutes',pg_catalog.clock_timestamp()+interval '2 hours','open'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','small_group','Alpha Group Meeting',
  pg_catalog.clock_timestamp()-interval '30 minutes',pg_catalog.clock_timestamp()+interval '30 minutes',
  pg_catalog.clock_timestamp()-interval '60 minutes',pg_catalog.clock_timestamp()+interval '2 hours','open'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa03','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,'church_service','Expired Service',
  pg_catalog.clock_timestamp()-interval '3 hours',pg_catalog.clock_timestamp()-interval '2 hours',
  pg_catalog.clock_timestamp()-interval '4 hours',pg_catalog.clock_timestamp()-interval '1 hour','open'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa04','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,'church_service','Future Check-in Service',
  pg_catalog.clock_timestamp()+interval '2 hours',pg_catalog.clock_timestamp()+interval '3 hours',
  pg_catalog.clock_timestamp()+interval '1 hour',pg_catalog.clock_timestamp()+interval '4 hours','open');

UPDATE private.church_attendance_sessions
   SET checkin_code_hash=pg_catalog.encode(extensions.digest('aaaaaaaaaaaaaaaaaaaaaaaa','sha256'),'hex'),
       checkin_code_expires_at=pg_catalog.clock_timestamp()-interval '1 minute'
 WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa03';
UPDATE private.church_attendance_sessions
   SET checkin_code_hash=pg_catalog.encode(extensions.digest('bbbbbbbbbbbbbbbbbbbbbbbb','sha256'),'hex'),
       checkin_code_expires_at=checkin_closes_at
 WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa04';

-- Existing manual record must remain authoritative when a member scans the QR code again.
INSERT INTO private.church_attendance_records(
 session_id,church_id,profile_id,attendance_status,checkin_method,marked_by
) VALUES (
 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 '66666666-6666-4666-8666-666666666666','excused','manual','11111111-1111-4111-8111-111111111111'
);

-- Verify storage and execute grants before exercising RPCs.
DO $security$
DECLARE v_function regprocedure;
BEGIN
    IF NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.church_attendance_sessions'::regclass)
       OR NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.church_attendance_records'::regclass)
       OR NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.church_attendance_audit_log'::regclass) THEN
        RAISE EXCEPTION 'Attendance private tables must have RLS enabled';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.church_attendance_records','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.church_attendance_records','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.church_attendance_records','SELECT') THEN
        RAISE EXCEPTION 'Browser/API roles must not have direct attendance-record reads';
    END IF;

    FOREACH v_function IN ARRAY ARRAY[
        'public.attendance_issue_checkin_code(uuid)'::regprocedure,
        'public.attendance_self_checkin(uuid,text)'::regprocedure,
        'public.attendance_mark_member(uuid,uuid,text,text)'::regprocedure,
        'public.attendance_set_visitor_count(uuid,integer,text)'::regprocedure,
        'public.attendance_set_session_status(uuid,text,text)'::regprocedure
    ] LOOP
        IF NOT pg_catalog.has_function_privilege('authenticated',v_function,'EXECUTE')
           OR pg_catalog.has_function_privilege('anon',v_function,'EXECUTE')
           OR pg_catalog.has_function_privilege('service_role',v_function,'EXECUTE') THEN
            RAISE EXCEPTION 'Unexpected RPC EXECUTE grants on %',v_function;
        END IF;
        IF EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p
            CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
            WHERE p.oid=v_function AND a.grantee=0 AND a.privilege_type='EXECUTE'
        ) THEN
            RAISE EXCEPTION 'PUBLIC retains EXECUTE on %',v_function;
        END IF;
        IF NOT (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid=v_function)
           OR NOT (SELECT proconfig @> ARRAY['search_path=""']::text[] FROM pg_catalog.pg_proc WHERE oid=v_function) THEN
            RAISE EXCEPTION 'RPC must remain SECURITY DEFINER with empty search_path: %',v_function;
        END IF;
    END LOOP;

    IF pg_catalog.has_function_privilege('authenticated','private.can_manage_attendance(uuid,uuid,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','private.attendance_profile_in_session(uuid,uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Private authorization helpers must not be callable by browser roles';
    END IF;
END;
$security$;

-- An authorised Church Admin issues a code, then rotates it. Only the newest code may work.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
SELECT pg_catalog.set_config('attendance_test.service_first_code',checkin_code,false),
       pg_catalog.set_config('attendance_test.service_first_url',checkin_url_path,false)
  FROM public.attendance_issue_checkin_code('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01');
-- A second rotation is intentionally separate so the first code can be proven invalid.
SELECT pg_catalog.set_config('attendance_test.service_current_code',checkin_code,false),
       pg_catalog.set_config('attendance_test.service_current_url',checkin_url_path,false),
       pg_catalog.set_config('attendance_test.service_expiry',expires_at::text,false)
  FROM public.attendance_issue_checkin_code('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01');
RESET ROLE;

DO $issue$
DECLARE
    v_first text:=pg_catalog.current_setting('attendance_test.service_first_code');
    v_current text:=pg_catalog.current_setting('attendance_test.service_current_code');
    v_url text:=pg_catalog.current_setting('attendance_test.service_current_url');
    v_expiry timestamptz:=pg_catalog.current_setting('attendance_test.service_expiry')::timestamptz;
    v_hash text;
    v_close timestamptz;
BEGIN
    IF v_first !~ '^[a-f0-9]{24}$' OR v_current !~ '^[a-f0-9]{24}$' OR v_first=v_current THEN
        RAISE EXCEPTION 'Issued codes must be fresh 24-character lowercase hex tokens';
    END IF;
    IF v_url NOT LIKE '/attendance.html?session=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01&code='||v_current THEN
        RAISE EXCEPTION 'Check-in URL must contain the correct session and latest server-issued token';
    END IF;
    SELECT checkin_code_hash,checkin_closes_at INTO v_hash,v_close
      FROM private.church_attendance_sessions
     WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01';
    IF v_hash IS DISTINCT FROM pg_catalog.encode(extensions.digest(v_current,'sha256'),'hex')
       OR v_hash=v_current OR v_expiry IS DISTINCT FROM v_close THEN
        RAISE EXCEPTION 'Only a digest is stored and expiry must match the server check-in close';
    END IF;
END;
$issue$;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
-- Rotation invalidates the old token; the current token checks in an eligible same-church member.
DO $checkin$
DECLARE
    v_old text:=pg_catalog.current_setting('attendance_test.service_first_code');
    v_current text:=pg_catalog.current_setting('attendance_test.service_current_code');
    v_result jsonb;
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',v_old);
        RAISE EXCEPTION 'Rotated QR token was incorrectly accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;

    v_result:=public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',v_current);
    IF v_result->>'status' IS DISTINCT FROM 'checked_in' THEN
        RAISE EXCEPTION 'Eligible member did not complete QR check-in: %',v_result;
    END IF;

    v_result:=public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',v_current);
    IF v_result->>'status' IS DISTINCT FROM 'already_checked_in' THEN
        RAISE EXCEPTION 'Duplicate QR check-in was not reported safely: %',v_result;
    END IF;
END;
$checkin$;

-- An existing manual status is not overwritten by a QR duplicate.
-- Invoke the public RPC as authenticated; inspect private storage only after RESET ROLE.
SELECT pg_catalog.set_config('request.jwt.claim.sub','66666666-6666-4666-8666-666666666666',false);
DO $manual_rpc$
DECLARE v_result jsonb;
BEGIN
    v_result:=public.attendance_self_checkin(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',
        pg_catalog.current_setting('attendance_test.service_current_code')
    );
    IF v_result->>'status' IS DISTINCT FROM 'already_checked_in' THEN
        RAISE EXCEPTION 'Existing manual attendance should be reported as already checked in';
    END IF;
END;
$manual_rpc$;
RESET ROLE;
DO $manual_storage$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM private.church_attendance_records
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01'
           AND profile_id='66666666-6666-4666-8666-666666666666'
           AND attendance_status='excused' AND checkin_method='manual'
    ) THEN
        RAISE EXCEPTION 'QR duplicate overwrote the administrator manual attendance record';
    END IF;
END;
$manual_storage$;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
-- Blocked, inactive and cross-church accounts cannot use a valid service code.
DO $blocked$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',pg_catalog.current_setting('attendance_test.service_current_code'));
        RAISE EXCEPTION 'Blocked profile was incorrectly admitted';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$blocked$;
SELECT pg_catalog.set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $inactive$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',pg_catalog.current_setting('attendance_test.service_current_code'));
        RAISE EXCEPTION 'Inactive profile was incorrectly admitted';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$inactive$;
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $cross_church$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',pg_catalog.current_setting('attendance_test.service_current_code'));
        RAISE EXCEPTION 'Cross-church profile was incorrectly admitted';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$cross_church$;

-- Group sessions accept only active same-church group members/leadership.
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
SELECT pg_catalog.set_config('attendance_test.group_code',checkin_code,false)
  FROM public.attendance_issue_checkin_code('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02');
SELECT pg_catalog.set_config('request.jwt.claim.sub','77777777-7777-4777-8777-777777777777',false);
DO $group_member$
DECLARE v_result jsonb;
BEGIN
    v_result:=public.attendance_self_checkin(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02',
        pg_catalog.current_setting('attendance_test.group_code')
    );
    IF v_result->>'status' IS DISTINCT FROM 'checked_in' THEN
        RAISE EXCEPTION 'Approved group member could not check in: %',v_result;
    END IF;
END;
$group_member$;
SELECT pg_catalog.set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $group_outsider$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02',pg_catalog.current_setting('attendance_test.group_code'));
        RAISE EXCEPTION 'Same-church group outsider was incorrectly admitted';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$group_outsider$;

-- Expired codes, future opening windows, closed sessions and revoked codes are rejected.
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $expired$
BEGIN
    BEGIN
        PERFORM public.attendance_issue_checkin_code('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa03');
        RAISE EXCEPTION 'Expired session unexpectedly issued a QR code';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$expired$;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $expired_checkin$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa03','aaaaaaaaaaaaaaaaaaaaaaaa');
        RAISE EXCEPTION 'Expired session accepted a check-in';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
END;
$expired_checkin$;
DO $future_window$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa04','bbbbbbbbbbbbbbbbbbbbbbbb');
        RAISE EXCEPTION 'Future check-in window accepted an early scan';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
END;
$future_window$;

-- Manual corrections and anonymous visitor-count notes enforce the database 8–500 character rule.
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $correction$
BEGIN
    BEGIN
        PERFORM public.attendance_mark_member(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',
            '66666666-6666-4666-8666-666666666666','present','short'
        );
        RAISE EXCEPTION 'Short correction reason was accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    BEGIN
        PERFORM public.attendance_mark_member(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',
            '66666666-6666-4666-8666-666666666666','present',pg_catalog.repeat('x',501)
        );
        RAISE EXCEPTION 'Oversized correction reason was accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    PERFORM public.attendance_mark_member(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',
        '66666666-6666-4666-8666-666666666666','present','Verified by the service desk'
    );
END;
$correction$;

DO $visitor_note$
BEGIN
    BEGIN
        PERFORM public.attendance_set_visitor_count('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',5,'short');
        RAISE EXCEPTION 'Short visitor-count note was accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    BEGIN
        PERFORM public.attendance_set_visitor_count('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',5,pg_catalog.repeat('x',501));
        RAISE EXCEPTION 'Oversized visitor-count note was accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    PERFORM public.attendance_set_visitor_count(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',5,'Count confirmed by welcome team'
    );
END;
$visitor_note$;

-- A non-manager cannot issue a code or update an attendance aggregate.
SELECT pg_catalog.set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $not_manager$
BEGIN
    BEGIN
        PERFORM public.attendance_issue_checkin_code('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01');
        RAISE EXCEPTION 'Unassigned member issued an attendance QR code';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
    BEGIN
        PERFORM public.attendance_set_visitor_count('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',7,'Count confirmed today');
        RAISE EXCEPTION 'Unassigned member changed visitor count';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$not_manager$;

-- Cancellation is terminal for both manual member attendance and anonymous visitor counts.
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
SELECT public.attendance_set_session_status(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02',
    'cancelled',
    'Group meeting cancelled'
);

DO $cancelled_mutations$
BEGIN
    BEGIN
        PERFORM public.attendance_mark_member(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02',
            '77777777-7777-4777-8777-777777777777',
            'late',
            'Correction after cancellation'
        );
        RAISE EXCEPTION 'Cancelled session accepted a manual attendance correction';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        PERFORM public.attendance_set_visitor_count(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02',
            4,
            'Visitor count after cancellation'
        );
        RAISE EXCEPTION 'Cancelled session accepted a visitor-count change';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$cancelled_mutations$;

RESET ROLE;
DO $cancelled_immutability$
BEGIN
    IF (SELECT status FROM private.church_attendance_sessions
         WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02') <> 'cancelled' THEN
        RAISE EXCEPTION 'Session was not cancelled';
    END IF;

    IF (SELECT visitor_count FROM private.church_attendance_sessions
         WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02') <> 0 THEN
        RAISE EXCEPTION 'Cancelled session visitor count changed after a rejected mutation';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.church_attendance_records
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02'
           AND profile_id='77777777-7777-4777-8777-777777777777'
           AND attendance_status='present'
           AND checkin_method='qr'
    ) THEN
        RAISE EXCEPTION 'Cancelled-session correction changed the pre-existing QR attendance record';
    END IF;

    IF (SELECT count(*) FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02'
           AND action='attendance_marked') <> 1
       OR EXISTS (
            SELECT 1 FROM private.church_attendance_audit_log
             WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02'
               AND action IN ('attendance_corrected','visitor_count_changed')
       )
       OR (SELECT count(*) FROM private.church_attendance_audit_log
            WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa02'
              AND action='session_cancelled') <> 1 THEN
        RAISE EXCEPTION 'Cancelled-session rejected writes changed the audit history';
    END IF;
END;
$cancelled_immutability$;

SET ROLE authenticated;

-- Closing a session clears the active token and prevents further check-in.
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
SELECT public.attendance_set_session_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01','closed',NULL);
RESET ROLE;
DO $closed$
DECLARE v_hash text; v_expiry timestamptz;
BEGIN
    SELECT checkin_code_hash,checkin_code_expires_at INTO v_hash,v_expiry
      FROM private.church_attendance_sessions
     WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01';
    IF v_hash IS NOT NULL OR v_expiry IS NOT NULL THEN
        RAISE EXCEPTION 'Closing a session did not revoke its QR token';
    END IF;
END;
$closed$;
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $closed_scan$
BEGIN
    BEGIN
        PERFORM public.attendance_self_checkin(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01',
            pg_catalog.current_setting('attendance_test.service_current_code')
        );
        RAISE EXCEPTION 'Closed session accepted a QR scan';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
END;
$closed_scan$;

RESET ROLE;

-- Audit outcomes: one actual QR mark (not its duplicate), two code issues, correction, visitor count and closure.
DO $audit$
BEGIN
    IF (SELECT count(*) FROM private.church_attendance_records
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01'
           AND profile_id='22222222-2222-4222-8222-222222222222'
           AND attendance_status='present' AND checkin_method='qr') <> 1 THEN
        RAISE EXCEPTION 'QR check-in must create exactly one present record';
    END IF;
    IF (SELECT count(*) FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01' AND action='checkin_code_issued') <> 2 THEN
        RAISE EXCEPTION 'Both issuance and rotation must be auditable';
    END IF;
    IF (SELECT count(*) FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01'
           AND target_profile_id='22222222-2222-4222-8222-222222222222'
           AND action='attendance_marked') <> 1 THEN
        RAISE EXCEPTION 'A duplicate QR scan must not create another attendance audit row';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01' AND action='attendance_corrected'
    ) OR NOT EXISTS (
        SELECT 1 FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01' AND action='visitor_count_changed'
    ) OR NOT EXISTS (
        SELECT 1 FROM private.church_attendance_audit_log
         WHERE session_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01' AND action='session_closed'
    ) THEN
        RAISE EXCEPTION 'Correction, visitor count and closure actions must all be audited';
    END IF;
    IF (SELECT visitor_count FROM private.church_attendance_sessions
         WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa01') <> 5 THEN
        RAISE EXCEPTION 'Visitor aggregate did not persist';
    END IF;
END;
$audit$;

SELECT 'PASS: attendance QR check-in, authorization, token lifecycle, correction and audit runtime tests' AS result;

-- P1-G aggregate report contract: no member identities or contact fields are returned.
\i supabase/migrations/20261217083000_add_church_attendance_reporting_rpc.sql
\i supabase/migrations/20261217083200_add_attendance_report_export_audit.sql

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $report$
DECLARE
    v_report record;
BEGIN
    SELECT * INTO STRICT v_report
      FROM public.get_church_attendance_report(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        pg_catalog.statement_timestamp()-INTERVAL '1 day',
        pg_catalog.statement_timestamp()+INTERVAL '1 day',
        NULL
      );

    IF v_report.session_count <> 4
       OR v_report.church_service_sessions <> 3
       OR v_report.small_group_sessions <> 1
       OR v_report.present_count <> 3
       OR v_report.late_count <> 0
       OR v_report.excused_count <> 0
       OR v_report.absent_count <> 0
       OR v_report.anonymous_visitor_count <> 5 THEN
        RAISE EXCEPTION 'Attendance report totals did not match authorised fixture records: %',v_report;
    END IF;

    SELECT * INTO STRICT v_report
      FROM public.get_church_attendance_report(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        pg_catalog.statement_timestamp()-INTERVAL '30 days',
        pg_catalog.statement_timestamp()-INTERVAL '29 days',
        NULL
      );
    IF v_report.session_count <> 0 OR v_report.present_count <> 0
       OR v_report.anonymous_visitor_count <> 0 THEN
        RAISE EXCEPTION 'An empty period must return zero aggregate totals';
    END IF;

    BEGIN
        PERFORM * FROM public.get_church_attendance_report(
            'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            pg_catalog.statement_timestamp()-INTERVAL '1 day',
            pg_catalog.statement_timestamp()+INTERVAL '1 day',
            NULL
        );
        RAISE EXCEPTION 'Cross-church attendance report access was incorrectly allowed';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;

    BEGIN
        PERFORM * FROM public.get_church_attendance_report(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            pg_catalog.statement_timestamp()-INTERVAL '181 days',
            pg_catalog.statement_timestamp(),
            NULL
        );
        RAISE EXCEPTION 'Attendance report accepted a period longer than 180 days';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;

    PERFORM public.record_attendance_report_export(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        pg_catalog.statement_timestamp()-INTERVAL '1 day',
        pg_catalog.statement_timestamp()+INTERVAL '1 day',
        NULL,
        1
    );
END;
$report$;
RESET ROLE;

DO $report_export_audit$
BEGIN
    IF (SELECT count(*) FROM private.church_report_export_audit_log
         WHERE church_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
           AND actor_profile_id='11111111-1111-4111-8111-111111111111'
           AND report_type='attendance' AND row_count=1) <> 1 THEN
        RAISE EXCEPTION 'Attendance report export metadata was not audited';
    END IF;
    IF pg_catalog.has_table_privilege('authenticated','private.church_report_export_audit_log','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.church_report_export_audit_log','SELECT') THEN
        RAISE EXCEPTION 'Browser roles must not read the report export audit log directly';
    END IF;
END;
$report_export_audit$;

DO $report_security$
DECLARE
    v_function regprocedure := 'public.get_church_attendance_report(uuid,timestamptz,timestamptz,text)'::regprocedure;
BEGIN
    IF NOT pg_catalog.has_function_privilege('authenticated',v_function,'EXECUTE')
       OR pg_catalog.has_function_privilege('anon',v_function,'EXECUTE')
       OR pg_catalog.has_function_privilege('service_role',v_function,'EXECUTE') THEN
        RAISE EXCEPTION 'Attendance report RPC execute grants are not restricted to authenticated';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
        WHERE p.oid=v_function AND a.grantee=0 AND a.privilege_type='EXECUTE'
    ) THEN
        RAISE EXCEPTION 'PUBLIC retains EXECUTE on the attendance reporting RPC';
    END IF;
    IF NOT (SELECT prosecdef AND proconfig @> ARRAY['search_path=""']::text[]
              FROM pg_catalog.pg_proc WHERE oid=v_function)
       OR pg_catalog.pg_get_userbyid((SELECT proowner FROM pg_catalog.pg_proc WHERE oid=v_function)) <> 'postgres' THEN
        RAISE EXCEPTION 'Attendance report RPC must be postgres-owned, SECURITY DEFINER and search_path empty';
    END IF;
END;
$report_security$;

SELECT 'PASS: P1-G attendance aggregate totals, church/session scope, period limits and RPC security' AS result;
