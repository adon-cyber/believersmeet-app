-- BelieversMeet — recurring church-service and small-group attendance.
-- Additive Preview/Staging migration. Event ticket admission stays separate.
-- All attendance data is private and accessed only through allowlist/role-checked RPCs.

BEGIN;

CREATE TABLE IF NOT EXISTS private.church_attendance_schedules (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    group_id uuid REFERENCES public.groups(id) ON DELETE CASCADE,
    session_type text NOT NULL CHECK (session_type IN ('church_service','small_group')),
    title text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(title)) BETWEEN 2 AND 140),
    location text,
    time_zone text NOT NULL,
    day_of_week smallint NOT NULL CHECK (day_of_week BETWEEN 0 AND 6),
    local_start_time time without time zone NOT NULL,
    duration_minutes smallint NOT NULL DEFAULT 120 CHECK (duration_minutes BETWEEN 15 AND 480),
    recurrence_interval_weeks smallint NOT NULL DEFAULT 1 CHECK (recurrence_interval_weeks BETWEEN 1 AND 4),
    starts_on date NOT NULL,
    ends_on date,
    is_active boolean NOT NULL DEFAULT true,
    created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_attendance_schedule_type_group_chk CHECK (
        (session_type='church_service' AND group_id IS NULL)
        OR (session_type='small_group' AND group_id IS NOT NULL)
    ),
    CONSTRAINT church_attendance_schedule_dates_chk CHECK (
        ends_on IS NULL OR ends_on >= starts_on
    )
);
CREATE INDEX IF NOT EXISTS church_attendance_schedules_church_active_idx
    ON private.church_attendance_schedules(church_id,is_active,starts_on);

CREATE TABLE IF NOT EXISTS private.church_attendance_sessions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    schedule_id uuid REFERENCES private.church_attendance_schedules(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    group_id uuid REFERENCES public.groups(id) ON DELETE RESTRICT,
    session_type text NOT NULL CHECK (session_type IN ('church_service','small_group')),
    title text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(title)) BETWEEN 2 AND 140),
    location text,
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    checkin_opens_at timestamptz NOT NULL,
    checkin_closes_at timestamptz NOT NULL,
    status text NOT NULL DEFAULT 'scheduled'
        CHECK (status IN ('scheduled','open','closed','cancelled')),
    visitor_count integer NOT NULL DEFAULT 0 CHECK (visitor_count BETWEEN 0 AND 10000),
    checkin_code_hash text,
    checkin_code_expires_at timestamptz,
    created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_attendance_session_type_group_chk CHECK (
        (session_type='church_service' AND group_id IS NULL)
        OR (session_type='small_group' AND group_id IS NOT NULL)
    ),
    CONSTRAINT church_attendance_session_times_chk CHECK (
        ends_at > starts_at
        AND checkin_opens_at < checkin_closes_at
        AND checkin_closes_at >= ends_at
    )
);
CREATE UNIQUE INDEX IF NOT EXISTS church_attendance_sessions_schedule_start_uidx
    ON private.church_attendance_sessions(schedule_id,starts_at)
    WHERE schedule_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS church_attendance_sessions_church_start_idx
    ON private.church_attendance_sessions(church_id,starts_at DESC);
CREATE INDEX IF NOT EXISTS church_attendance_sessions_group_start_idx
    ON private.church_attendance_sessions(group_id,starts_at DESC)
    WHERE group_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS private.church_attendance_records (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    session_id uuid NOT NULL REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    attendance_status text NOT NULL
        CHECK (attendance_status IN ('present','late','excused','absent')),
    checkin_method text NOT NULL DEFAULT 'manual'
        CHECK (checkin_method IN ('manual','qr')),
    marked_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    marked_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_attendance_records_session_profile_uidx UNIQUE(session_id,profile_id)
);
CREATE INDEX IF NOT EXISTS church_attendance_records_church_profile_idx
    ON private.church_attendance_records(church_id,profile_id,marked_at DESC);
CREATE INDEX IF NOT EXISTS church_attendance_records_session_status_idx
    ON private.church_attendance_records(session_id,attendance_status);

CREATE TABLE IF NOT EXISTS private.church_attendance_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    session_id uuid REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT,
    record_id uuid REFERENCES private.church_attendance_records(id) ON DELETE RESTRICT,
    target_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    action text NOT NULL CHECK (action IN (
        'schedule_created','session_opened','session_closed','session_cancelled',
        'attendance_marked','attendance_corrected','visitor_count_changed','checkin_code_issued'
    )),
    previous_value jsonb,
    new_value jsonb,
    reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX IF NOT EXISTS church_attendance_audit_church_created_idx
    ON private.church_attendance_audit_log(church_id,created_at DESC);
CREATE INDEX IF NOT EXISTS church_attendance_audit_session_created_idx
    ON private.church_attendance_audit_log(session_id,created_at DESC)
    WHERE session_id IS NOT NULL;

ALTER TABLE private.church_attendance_schedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_audit_log ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.church_attendance_schedules FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.church_attendance_sessions FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.church_attendance_records FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.church_attendance_audit_log FROM PUBLIC,anon,authenticated,service_role;

COMMENT ON TABLE private.church_attendance_schedules IS
    'Recurring local-time schedules for church services and small-group meetings.';
COMMENT ON TABLE private.church_attendance_sessions IS
    'Materialized service/group meeting occurrences. Separate from public.events and event ticket admission.';
COMMENT ON TABLE private.church_attendance_records IS
    'Private member attendance records. Visitor attendance is stored as an aggregate count without collecting visitor PII.';
COMMENT ON TABLE private.church_attendance_audit_log IS
    'Append-only history of attendance administration and manual corrections.';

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

    -- Validate the type/group pairing and church ownership before any
    -- Church Admin or Super Admin permission shortcut is evaluated.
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

    IF p_group_id IS NULL AND p_session_type IN ('church_service') AND v_actor_role='pastor' THEN
        RETURN true;
    END IF;

    IF p_group_id IS NOT NULL AND p_session_type='small_group' THEN
        RETURN EXISTS (
            SELECT 1
              FROM public.groups g
             WHERE g.id=p_group_id
               AND g.church_id=p_church_id
               AND (
                    g.leader_user_id=v_actor_id
                    OR g.group_admin_user_id=v_actor_id
                    OR g.created_by=v_actor_id
               )
        );
    END IF;

    RETURN false;
END;
$function$;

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
                     AND p.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
               )
           )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.generate_attendance_sessions(
    p_schedule_id uuid,
    p_days_forward integer DEFAULT 60
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_schedule private.church_attendance_schedules%ROWTYPE;
    v_day date;
    v_start_at timestamptz;
    v_inserted integer;
    v_total integer := 0;
    v_until date;
BEGIN
    SELECT s.* INTO v_schedule
      FROM private.church_attendance_schedules s
     WHERE s.id=p_schedule_id
       AND s.is_active=true;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Attendance schedule not found or inactive.'
            USING ERRCODE='P0002';
    END IF;

    IF p_days_forward IS NULL OR p_days_forward NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Session generation window must be between 1 and 120 days.'
            USING ERRCODE='22023';
    END IF;

    v_until := LEAST(
        COALESCE(v_schedule.ends_on,CURRENT_DATE+p_days_forward),
        CURRENT_DATE+p_days_forward
    );

    FOR v_day IN
        SELECT series_day::date
          FROM pg_catalog.generate_series(
              GREATEST(v_schedule.starts_on,CURRENT_DATE)::timestamp,
              v_until::timestamp,
              interval '1 day'
          ) AS series_day
         WHERE EXTRACT(DOW FROM series_day)::integer=v_schedule.day_of_week
           AND (
               ((series_day::date-v_schedule.starts_on)/7)
               % v_schedule.recurrence_interval_weeks
           )=0
    LOOP
        v_start_at := (v_day+v_schedule.local_start_time)
            AT TIME ZONE v_schedule.time_zone;

        INSERT INTO private.church_attendance_sessions(
            schedule_id,church_id,group_id,session_type,title,location,
            starts_at,ends_at,checkin_opens_at,checkin_closes_at,status,created_by
        )
        VALUES(
            v_schedule.id,v_schedule.church_id,v_schedule.group_id,
            v_schedule.session_type,v_schedule.title,v_schedule.location,
            v_start_at,
            v_start_at+pg_catalog.make_interval(mins=>v_schedule.duration_minutes),
            v_start_at-interval '60 minutes',
            v_start_at+pg_catalog.make_interval(mins=>v_schedule.duration_minutes)+interval '120 minutes',
            'scheduled',v_schedule.created_by
        )
        ON CONFLICT (schedule_id,starts_at) WHERE schedule_id IS NOT NULL DO NOTHING;

        GET DIAGNOSTICS v_inserted=ROW_COUNT;
        v_total:=v_total+v_inserted;
    END LOOP;

    RETURN v_total;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_list_manageable_groups(
    p_church_id uuid
)
RETURNS TABLE(group_id uuid,group_name text,group_category text,leader_user_id uuid,group_admin_user_id uuid)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and church scope are required.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    SELECT g.id,g.name,g.category,g.leader_user_id,g.group_admin_user_id
      FROM public.groups g
     WHERE g.church_id=p_church_id
       AND private.can_manage_attendance(p_church_id,g.id,'small_group')
     ORDER BY g.name;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_create_schedule(
    p_church_id uuid,
    p_group_id uuid,
    p_session_type text,
    p_title text,
    p_location text,
    p_time_zone text,
    p_day_of_week integer,
    p_local_start_time time without time zone,
    p_duration_minutes integer,
    p_recurrence_interval_weeks integer,
    p_starts_on date,
    p_ends_on date DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_schedule_id uuid;
    v_title text:=NULLIF(pg_catalog.btrim(COALESCE(p_title,'')),'');
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and church scope are required.'
            USING ERRCODE='42501';
    END IF;

    IF p_session_type NOT IN ('church_service','small_group')
       OR (p_session_type='church_service' AND p_group_id IS NOT NULL)
       OR (p_session_type='small_group' AND p_group_id IS NULL) THEN
        RAISE EXCEPTION 'Choose a church service or a small-group meeting and matching group.'
            USING ERRCODE='22023';
    END IF;

    IF v_title IS NULL OR pg_catalog.length(v_title) NOT BETWEEN 2 AND 140
       OR p_day_of_week NOT BETWEEN 0 AND 6
       OR p_duration_minutes NOT BETWEEN 15 AND 480
       OR p_recurrence_interval_weeks NOT BETWEEN 1 AND 4
       OR p_starts_on IS NULL
       OR (p_ends_on IS NOT NULL AND p_ends_on<p_starts_on)
       OR p_local_start_time IS NULL
       OR p_time_zone IS NULL
       OR NOT EXISTS(SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name=p_time_zone) THEN
        RAISE EXCEPTION 'Review the title, weekday, start time, timezone, duration, recurrence and date range.'
            USING ERRCODE='22023';
    END IF;

    IF NOT private.can_manage_attendance(p_church_id,p_group_id,p_session_type) THEN
        RAISE EXCEPTION 'You are not authorized to create attendance for this service or group.'
            USING ERRCODE='42501';
    END IF;

    INSERT INTO private.church_attendance_schedules(
        church_id,group_id,session_type,title,location,time_zone,day_of_week,
        local_start_time,duration_minutes,recurrence_interval_weeks,
        starts_on,ends_on,created_by
    )
    VALUES(
        p_church_id,p_group_id,p_session_type,v_title,
        NULLIF(pg_catalog.btrim(COALESCE(p_location,'')),''),
        p_time_zone,p_day_of_week,p_local_start_time,p_duration_minutes,
        p_recurrence_interval_weeks,p_starts_on,p_ends_on,v_actor
    )
    RETURNING id INTO v_schedule_id;

    INSERT INTO private.church_attendance_audit_log(
        church_id,actor_user_id,action,new_value,reason
    )
    VALUES(
        p_church_id,v_actor,'schedule_created',
        pg_catalog.jsonb_build_object(
            'schedule_id',v_schedule_id,'group_id',p_group_id,
            'session_type',p_session_type,'title',v_title,
            'time_zone',p_time_zone,'day_of_week',p_day_of_week,
            'local_start_time',p_local_start_time,
            'duration_minutes',p_duration_minutes,
            'recurrence_interval_weeks',p_recurrence_interval_weeks,
            'starts_on',p_starts_on,'ends_on',p_ends_on
        ),
        'Created recurring attendance schedule'
    );

    PERFORM private.generate_attendance_sessions(v_schedule_id,60);
    RETURN v_schedule_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_expand_schedule(
    p_schedule_id uuid,
    p_days_forward integer DEFAULT 60
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_schedule private.church_attendance_schedules%ROWTYPE;
BEGIN
    SELECT s.* INTO v_schedule
      FROM private.church_attendance_schedules s
     WHERE s.id=p_schedule_id AND s.is_active=true;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_schedule.church_id,v_schedule.group_id,v_schedule.session_type) THEN
        RAISE EXCEPTION 'Schedule not found or you are not authorized to expand it.'
            USING ERRCODE='42501';
    END IF;

    RETURN private.generate_attendance_sessions(p_schedule_id,p_days_forward);
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_list_sessions(
    p_church_id uuid,
    p_from timestamptz DEFAULT (pg_catalog.now()-interval '30 days'),
    p_to timestamptz DEFAULT (pg_catalog.now()+interval '90 days')
)
RETURNS TABLE(
    session_id uuid,
    schedule_id uuid,
    church_id uuid,
    group_id uuid,
    group_name text,
    session_type text,
    title text,
    location text,
    starts_at timestamptz,
    ends_at timestamptz,
    status text,
    visitor_count integer,
    expected_count bigint,
    present_count bigint,
    late_count bigint,
    excused_count bigint,
    absent_count bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL
       OR p_from IS NULL OR p_to IS NULL OR p_to<=p_from
       OR p_to-p_from>interval '180 days' THEN
        RAISE EXCEPTION 'Valid attendance reporting dates are required.'
            USING ERRCODE='22023';
    END IF;

    RETURN QUERY
    SELECT s.id,s.schedule_id,s.church_id,s.group_id,g.name,
           s.session_type,s.title,s.location,s.starts_at,s.ends_at,
           s.status,s.visitor_count,
           (
               SELECT pg_catalog.count(*)
                 FROM public.profiles p
                WHERE p.church_id=s.church_id
                  AND p.status='active'
                  AND COALESCE(p.is_blocked,false)=false
                  AND (
                      s.group_id IS NULL
                      OR private.attendance_profile_in_session(s.id,p.id)
                  )
           )::bigint,
           (SELECT pg_catalog.count(*) FROM private.church_attendance_records r WHERE r.session_id=s.id AND r.attendance_status='present')::bigint,
           (SELECT pg_catalog.count(*) FROM private.church_attendance_records r WHERE r.session_id=s.id AND r.attendance_status='late')::bigint,
           (SELECT pg_catalog.count(*) FROM private.church_attendance_records r WHERE r.session_id=s.id AND r.attendance_status='excused')::bigint,
           (SELECT pg_catalog.count(*) FROM private.church_attendance_records r WHERE r.session_id=s.id AND r.attendance_status='absent')::bigint
      FROM private.church_attendance_sessions s
      LEFT JOIN public.groups g ON g.id=s.group_id
     WHERE s.church_id=p_church_id
       AND s.starts_at>=p_from
       AND s.starts_at<=p_to
       AND private.can_manage_attendance(s.church_id,s.group_id,s.session_type)
     ORDER BY s.starts_at DESC
     LIMIT 250;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_get_session_roster(
    p_session_id uuid
)
RETURNS TABLE(
    profile_id uuid,
    display_name text,
    role text,
    attendance_status text,
    checkin_method text,
    marked_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
    SELECT s.* INTO v_session
      FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id;

    IF NOT FOUND
       OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
        RAISE EXCEPTION 'Session not found or you are not authorized to view its roster.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    WITH roster_ids AS (
        SELECT p.id
          FROM public.profiles p
         WHERE p.church_id=v_session.church_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
           AND v_session.group_id IS NULL
        UNION
        SELECT p.id
          FROM public.group_members gm
          JOIN public.profiles p ON p.id=gm.user_id
         WHERE v_session.group_id IS NOT NULL
           AND gm.group_id=v_session.group_id
           AND gm.status='approved'
           AND p.church_id=v_session.church_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
        UNION
        SELECT p.id
          FROM public.groups g
          JOIN public.profiles p
            ON p.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
         WHERE v_session.group_id IS NOT NULL
           AND g.id=v_session.group_id
           AND p.church_id=v_session.church_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
    )
    SELECT p.id,
           COALESCE(NULLIF(ci.display_name,''),NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Member'),
           p.role,
           COALESCE(r.attendance_status,'not_marked'),
           r.checkin_method,
           r.marked_at
      FROM roster_ids ids
      JOIN public.profiles p ON p.id=ids.id
      LEFT JOIN private.chat_identities ci ON ci.user_id=p.id
      LEFT JOIN private.church_attendance_records r
        ON r.session_id=v_session.id AND r.profile_id=p.id
     ORDER BY COALESCE(NULLIF(ci.display_name,''),NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Member');
END;
$function$;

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
        RAISE EXCEPTION 'You are not authorized to mark this attendance session.'
            USING ERRCODE='42501';
    END IF;

    IF p_profile_id IS NULL
       OR p_status NOT IN ('present','late','excused','absent')
       OR NOT private.attendance_profile_in_session(p_session_id,p_profile_id) THEN
        RAISE EXCEPTION 'Choose an active member belonging to this service or group.'
            USING ERRCODE='22023';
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
        RAISE EXCEPTION 'Provide an 8 to 500 character reason when correcting a saved attendance record.'
            USING ERRCODE='22023';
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
        RAISE EXCEPTION 'You are not authorized to update this session.'
            USING ERRCODE='42501';
    END IF;

    IF p_visitor_count IS NULL OR p_visitor_count NOT BETWEEN 0 AND 10000
       OR v_reason IS NULL OR pg_catalog.length(v_reason)<8 OR pg_catalog.length(v_reason)>500 THEN
        RAISE EXCEPTION 'Enter a visitor count from 0 to 10,000 and an 8 to 500 character reason.'
            USING ERRCODE='22023';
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
        RAISE EXCEPTION 'You are not authorized to update this session.'
            USING ERRCODE='42501';
    END IF;

    IF p_new_status NOT IN ('open','closed','cancelled')
       OR (p_new_status='open' AND v_session.status NOT IN ('scheduled','closed'))
       OR (p_new_status='closed' AND v_session.status NOT IN ('open','scheduled'))
       OR (p_new_status='cancelled' AND v_session.status NOT IN ('scheduled','open')) THEN
        RAISE EXCEPTION 'This session cannot be moved to the selected status.'
            USING ERRCODE='22023';
    END IF;

    IF p_new_status='cancelled' AND (v_reason IS NULL OR pg_catalog.length(v_reason)<8 OR pg_catalog.length(v_reason)>500) THEN
        RAISE EXCEPTION 'Provide an 8 to 500 character cancellation reason.'
            USING ERRCODE='22023';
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
        RAISE EXCEPTION 'You are not authorized to issue a check-in code.'
            USING ERRCODE='42501';
    END IF;

    IF v_session.status<>'open' OR v_session.checkin_closes_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Open the session during its check-in window before issuing a code.'
            USING ERRCODE='55000';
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
        RAISE EXCEPTION 'A valid sign-in, session and check-in code are required.'
            USING ERRCODE='42501';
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
        RAISE EXCEPTION 'This check-in code is invalid, expired or outside the session check-in window.'
            USING ERRCODE='22023';
    END IF;

    SELECT p.* INTO v_profile
      FROM public.profiles p
     WHERE p.id=v_actor
       AND p.church_id=v_session.church_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,false)=false;

    IF NOT FOUND OR NOT private.attendance_profile_in_session(p_session_id,v_actor) THEN
        RAISE EXCEPTION 'Your active account is not on this church or group attendance roster.'
            USING ERRCODE='42501';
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
            'status','already_checked_in',
            'session_id',p_session_id,
            'title',v_session.title,
            'starts_at',v_session.starts_at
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
        'status','checked_in',
        'session_id',p_session_id,
        'title',v_session.title,
        'starts_at',v_session.starts_at,
        'checked_in_at',v_marked_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_my_history(
    p_limit integer DEFAULT 50
)
RETURNS TABLE(
    session_id uuid,
    church_name text,
    group_name text,
    title text,
    session_type text,
    starts_at timestamptz,
    attendance_status text,
    checkin_method text,
    marked_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sign-in is required.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    SELECT s.id,c.name,g.name,s.title,s.session_type,s.starts_at,
           r.attendance_status,r.checkin_method,r.marked_at
      FROM private.church_attendance_records r
      JOIN private.church_attendance_sessions s ON s.id=r.session_id
      JOIN public.churches c ON c.id=s.church_id
      LEFT JOIN public.groups g ON g.id=s.group_id
     WHERE r.profile_id=auth.uid()
     ORDER BY s.starts_at DESC
     LIMIT LEAST(GREATEST(COALESCE(p_limit,50),1),100);
END;
$function$;

-- Only authenticated users may invoke the public RPCs. Each RPC repeats its
-- own server-side authorization; the private helpers stay non-callable.
REVOKE ALL ON FUNCTION private.can_manage_attendance(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.attendance_profile_in_session(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.generate_attendance_sessions(uuid,integer) FROM PUBLIC,anon,authenticated,service_role;

REVOKE ALL ON FUNCTION public.attendance_list_manageable_groups(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_create_schedule(uuid,uuid,text,text,text,text,integer,time without time zone,integer,integer,date,date) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_expand_schedule(uuid,integer) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_list_sessions(uuid,timestamptz,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_get_session_roster(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_set_session_status(uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_issue_checkin_code(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_self_checkin(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.attendance_my_history(integer) FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.attendance_list_manageable_groups(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_create_schedule(uuid,uuid,text,text,text,text,integer,time without time zone,integer,integer,date,date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_expand_schedule(uuid,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_list_sessions(uuid,timestamptz,timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_get_session_roster(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_session_status(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_issue_checkin_code(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_self_checkin(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_my_history(integer) TO authenticated;

COMMIT;
