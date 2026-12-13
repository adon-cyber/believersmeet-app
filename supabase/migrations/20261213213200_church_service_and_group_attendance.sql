-- Recurring church-service and small-group attendance.
-- Attendance is separate from event admission: no ticket, coupon, or payment state is read or changed.
-- Tables are private and all reads/writes go through narrow authenticated RPCs.

CREATE TABLE IF NOT EXISTS private.church_attendance_series (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    session_type text NOT NULL CHECK (session_type IN ('service', 'group')),
    group_id uuid REFERENCES public.groups(id) ON DELETE RESTRICT,
    title text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 120),
    location text CHECK (location IS NULL OR length(location) <= 240),
    time_zone text NOT NULL,
    weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),
    local_start_time time NOT NULL,
    duration_minutes smallint NOT NULL DEFAULT 120 CHECK (duration_minutes BETWEEN 15 AND 720),
    interval_weeks smallint NOT NULL DEFAULT 1 CHECK (interval_weeks BETWEEN 1 AND 8),
    starts_on date NOT NULL,
    ends_on date,
    is_active boolean NOT NULL DEFAULT true,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT church_attendance_series_scope_chk CHECK (
        (session_type = 'service' AND group_id IS NULL)
        OR (session_type = 'group' AND group_id IS NOT NULL)
    ),
    CONSTRAINT church_attendance_series_dates_chk CHECK (
        ends_on IS NULL OR ends_on >= starts_on
    ),
);

CREATE INDEX IF NOT EXISTS church_attendance_series_church_active_idx
    ON private.church_attendance_series (church_id, is_active, weekday);

CREATE TABLE IF NOT EXISTS private.church_attendance_sessions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    series_id uuid REFERENCES private.church_attendance_series(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    session_type text NOT NULL CHECK (session_type IN ('service', 'group')),
    group_id uuid REFERENCES public.groups(id) ON DELETE RESTRICT,
    title text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 120),
    location text CHECK (location IS NULL OR length(location) <= 240),
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    status text NOT NULL DEFAULT 'scheduled'
        CHECK (status IN ('scheduled', 'open', 'closed', 'cancelled')),
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT church_attendance_sessions_range_chk CHECK (ends_at > starts_at),
    CONSTRAINT church_attendance_sessions_scope_chk CHECK (
        (session_type = 'service' AND group_id IS NULL)
        OR (session_type = 'group' AND group_id IS NOT NULL)
    ),
    CONSTRAINT church_attendance_sessions_id_church_uk UNIQUE (id, church_id),
);

CREATE UNIQUE INDEX IF NOT EXISTS church_attendance_sessions_series_start_uidx
    ON private.church_attendance_sessions (series_id, starts_at)
    WHERE series_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS church_attendance_sessions_church_start_idx
    ON private.church_attendance_sessions (church_id, starts_at DESC);

CREATE TABLE IF NOT EXISTS private.church_attendance_entries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    session_id uuid NOT NULL,
    church_id uuid NOT NULL,
    attendee_type text NOT NULL CHECK (attendee_type IN ('member', 'visitor')),
    member_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    visitor_name text CHECK (visitor_name IS NULL OR length(btrim(visitor_name)) BETWEEN 2 AND 120),
    visitor_contact text CHECK (visitor_contact IS NULL OR length(visitor_contact) <= 160),
    visitor_contact_consent boolean NOT NULL DEFAULT false,
    attendance_status text NOT NULL
        CHECK (attendance_status IN ('present', 'late', 'excused', 'absent')),
    checked_in_at timestamptz,
    recorded_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    updated_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT church_attendance_entries_scope_fk
        FOREIGN KEY (session_id, church_id)
        REFERENCES private.church_attendance_sessions(id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT church_attendance_entries_identity_chk CHECK (
        (attendee_type = 'member' AND member_id IS NOT NULL
            AND visitor_name IS NULL AND visitor_contact IS NULL)
        OR
        (attendee_type = 'visitor' AND member_id IS NULL
            AND visitor_name IS NOT NULL
            AND (visitor_contact IS NULL OR visitor_contact_consent IS TRUE))
    ),
    CONSTRAINT church_attendance_entries_checkin_chk CHECK (
        (attendance_status IN ('present', 'late') AND checked_in_at IS NOT NULL)
        OR (attendance_status IN ('excused', 'absent') AND checked_in_at IS NULL)
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS church_attendance_entries_member_once_uidx
    ON private.church_attendance_entries (session_id, member_id)
    WHERE attendee_type = 'member' AND member_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS church_attendance_entries_visitor_contact_once_uidx
    ON private.church_attendance_entries (session_id, lower(btrim(visitor_contact)))
    WHERE attendee_type = 'visitor'
      AND visitor_contact IS NOT NULL
      AND btrim(visitor_contact) <> '';

CREATE INDEX IF NOT EXISTS church_attendance_entries_session_status_idx
    ON private.church_attendance_entries (session_id, attendance_status);

CREATE TABLE IF NOT EXISTS private.church_attendance_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    entry_id uuid NOT NULL REFERENCES private.church_attendance_entries(id) ON DELETE RESTRICT,
    session_id uuid NOT NULL REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT,
    changed_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    old_status text NOT NULL,
    new_status text NOT NULL,
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 5 AND 500),
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX IF NOT EXISTS church_attendance_audit_entry_changed_idx
    ON private.church_attendance_audit (entry_id, changed_at DESC);

ALTER TABLE private.church_attendance_series ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_attendance_audit ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.church_attendance_series,
    private.church_attendance_sessions,
    private.church_attendance_entries,
    private.church_attendance_audit
FROM PUBLIC, anon, authenticated;

COMMENT ON TABLE private.church_attendance_series IS
    'Recurring church-service or small-group meeting schedules. Generated session occurrences are held separately.';
COMMENT ON TABLE private.church_attendance_sessions IS
    'Individual service or small-group attendance sessions. Separate from event tickets and event admission.';
COMMENT ON TABLE private.church_attendance_entries IS
    'Private member and visitor attendance entries. Member entries are unique per session; visitor contacts are de-duplicated per session.';
COMMENT ON TABLE private.church_attendance_audit IS
    'Append-only status correction history. Every correction requires a reason and an authenticated actor.';

-- The manager check is intentionally narrower than general church content access:
-- Church Admins and Pastors can manage church services; group creators/leaders/admins
-- can manage only their assigned group sessions. Deacons may manage a group only
-- where they are actually appointed as its leader or group administrator.
CREATE OR REPLACE FUNCTION private.attendance_can_manage(
    p_church_id uuid,
    p_group_id uuid,
    p_session_type text,
    p_actor_id uuid DEFAULT auth.uid()
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        p_church_id IS NOT NULL
        AND p_actor_id IS NOT NULL
        AND p_session_type IN ('service', 'group')
        AND (
            (p_session_type = 'service' AND p_group_id IS NULL)
            OR (
                p_session_type = 'group'
                AND p_group_id IS NOT NULL
                AND EXISTS (
                    SELECT 1
                    FROM public.groups AS scoped_group
                    WHERE scoped_group.id = p_group_id
                      AND scoped_group.church_id = p_church_id
                )
            )
        )
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            INNER JOIN public.churches AS c
                ON c.id = p.church_id
            WHERE p.id = p_actor_id
              AND p.church_id = p_church_id
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
              AND c.status = 'approved'
              AND private.church_has_subscription_entitlement(
                  p_church_id,
                  pg_catalog.statement_timestamp()
              )
              AND (
                  (
                      p.role = 'church_admin'
                      AND public.can_manage_church_content(p_church_id)
                  )
                  OR (
                      p.role = 'pastor'
                      AND p_session_type IN ('service', 'group')
                  )
                  OR (
                      p_session_type = 'group'
                      AND p_group_id IS NOT NULL
                      AND EXISTS (
                          SELECT 1
                          FROM public.groups AS g
                          WHERE g.id = p_group_id
                            AND g.church_id = p_church_id
                            AND p_actor_id IN (
                                g.created_by,
                                g.leader_user_id,
                                g.group_admin_user_id
                            )
                      )
                  )
              )
        );
$function$;

CREATE OR REPLACE FUNCTION private.attendance_can_manage_session(
    p_session_id uuid,
    p_actor_id uuid DEFAULT auth.uid()
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM private.church_attendance_sessions AS s
        WHERE s.id = p_session_id
          AND private.attendance_can_manage(
              s.church_id, s.group_id, s.session_type, p_actor_id
          )
    );
$function$;

CREATE OR REPLACE FUNCTION private.attendance_generate_series_sessions(
    p_series_id uuid,
    p_until date DEFAULT (CURRENT_DATE + 90)
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_series private.church_attendance_series%ROWTYPE;
    v_actor uuid := auth.uid();
    v_first_date date;
    v_final_date date;
    v_session_date date;
    v_starts_at timestamptz;
    v_inserted integer := 0;
BEGIN
    SELECT *
      INTO v_series
      FROM private.church_attendance_series
     WHERE id = p_series_id
     FOR UPDATE;

    IF NOT FOUND OR v_series.is_active IS NOT TRUE THEN
        RETURN 0;
    END IF;

    IF NOT private.attendance_can_manage(
        v_series.church_id, v_series.group_id, v_series.session_type, v_actor
    ) THEN
        RAISE EXCEPTION 'You are not authorized to manage this attendance schedule.'
            USING ERRCODE = '42501';
    END IF;

    v_first_date := v_series.starts_on
        + ((v_series.weekday - EXTRACT(ISODOW FROM v_series.starts_on)::integer + 7) % 7);
    v_final_date := LEAST(
        COALESCE(v_series.ends_on, p_until),
        p_until
    );

    IF v_first_date > v_final_date THEN
        RETURN 0;
    END IF;

    FOR v_session_date IN
        SELECT gs::date
          FROM pg_catalog.generate_series(
              v_first_date::timestamp,
              v_final_date::timestamp,
              pg_catalog.make_interval(days => (7 * v_series.interval_weeks)::integer)
          ) AS gs
    LOOP
        v_starts_at := (v_session_date + v_series.local_start_time)
            AT TIME ZONE v_series.time_zone;

        INSERT INTO private.church_attendance_sessions (
            series_id, church_id, session_type, group_id,
            title, location, starts_at, ends_at, created_by
        )
        VALUES (
            v_series.id, v_series.church_id, v_series.session_type, v_series.group_id,
            v_series.title, v_series.location, v_starts_at,
            v_starts_at + pg_catalog.make_interval(mins => v_series.duration_minutes),
            v_series.created_by
        )
        ON CONFLICT (series_id, starts_at) WHERE series_id IS NOT NULL
        DO NOTHING;

        IF FOUND THEN
            v_inserted := v_inserted + 1;
        END IF;
    END LOOP;

    RETURN v_inserted;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_profile public.profiles%ROWTYPE;
    v_church_name text;
    v_can_manage_service boolean := false;
    v_can_manage_group boolean := false;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sign in to access church attendance.'
            USING ERRCODE = '42501';
    END IF;

    SELECT *
      INTO v_profile
      FROM public.profiles
     WHERE id = auth.uid();

    IF NOT FOUND
       OR v_profile.status IS DISTINCT FROM 'active'
       OR COALESCE(v_profile.is_blocked, false) IS TRUE
       OR v_profile.church_id IS NULL THEN
        RETURN jsonb_build_object('allowed', false, 'reason', 'active_church_membership_required');
    END IF;

    SELECT c.name
      INTO v_church_name
      FROM public.churches AS c
     WHERE c.id = v_profile.church_id
       AND c.status = 'approved';

    IF NOT FOUND
       OR NOT private.church_has_subscription_entitlement(
           v_profile.church_id, pg_catalog.statement_timestamp()
       ) THEN
        RETURN jsonb_build_object('allowed', false, 'reason', 'church_not_active');
    END IF;

    v_can_manage_service := private.attendance_can_manage(
        v_profile.church_id, NULL, 'service', auth.uid()
    );

    SELECT EXISTS (
        SELECT 1
        FROM public.groups AS g
        WHERE g.church_id = v_profile.church_id
          AND private.attendance_can_manage(
              v_profile.church_id, g.id, 'group', auth.uid()
          )
    )
    INTO v_can_manage_group;

    IF NOT v_can_manage_service AND NOT v_can_manage_group THEN
        RETURN jsonb_build_object('allowed', false, 'reason', 'attendance_manager_required');
    END IF;

    RETURN jsonb_build_object(
        'allowed', true,
        'church_id', v_profile.church_id,
        'church_name', v_church_name,
        'role', v_profile.role,
        'can_manage_service', v_can_manage_service,
        'can_manage_groups', v_can_manage_group
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_list_groups()
RETURNS TABLE (
    group_id uuid,
    group_name text,
    category text,
    meeting_time text,
    member_count bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active church account is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        g.id,
        g.name,
        g.category,
        g.meeting_time,
        (
            SELECT pg_catalog.count(*)
            FROM public.group_members AS gm
            INNER JOIN public.profiles AS p ON p.id = gm.user_id
            WHERE gm.group_id = g.id
              AND gm.status = 'approved'
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
        ) AS member_count
    FROM public.groups AS g
    WHERE g.church_id = v_church_id
      AND private.attendance_can_manage(v_church_id, g.id, 'group', auth.uid())
    ORDER BY g.name;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_create_series(
    p_session_type text,
    p_group_id uuid,
    p_title text,
    p_location text,
    p_time_zone text,
    p_weekday smallint,
    p_local_start_time time,
    p_duration_minutes smallint,
    p_interval_weeks smallint,
    p_starts_on date,
    p_ends_on date DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_series_id uuid;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to create an attendance schedule.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active church account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_session_type NOT IN ('service', 'group')
       OR (p_session_type = 'service' AND p_group_id IS NOT NULL)
       OR (p_session_type = 'group' AND p_group_id IS NULL) THEN
        RAISE EXCEPTION 'Choose a valid church service or group session.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.attendance_can_manage(
        v_church_id, p_group_id, p_session_type, v_actor
    ) THEN
        RAISE EXCEPTION 'You are not authorized to create this attendance schedule.'
            USING ERRCODE = '42501';
    END IF;

    IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 2 AND 120
       OR p_time_zone IS NULL OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = p_time_zone
       )
       OR p_weekday NOT BETWEEN 1 AND 7
       OR p_local_start_time IS NULL
       OR p_duration_minutes NOT BETWEEN 15 AND 720
       OR p_interval_weeks NOT BETWEEN 1 AND 8
       OR p_starts_on IS NULL
       OR (p_ends_on IS NOT NULL AND p_ends_on < p_starts_on)
       OR (p_location IS NOT NULL AND length(p_location) > 240) THEN
        RAISE EXCEPTION 'Review the schedule title, location, timezone, recurrence and date range.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.church_attendance_series (
        church_id, session_type, group_id, title, location, time_zone,
        weekday, local_start_time, duration_minutes, interval_weeks,
        starts_on, ends_on, created_by
    )
    VALUES (
        v_church_id, p_session_type, p_group_id, btrim(p_title),
        NULLIF(btrim(COALESCE(p_location, '')), ''), p_time_zone,
        p_weekday, p_local_start_time, p_duration_minutes, p_interval_weeks,
        p_starts_on, p_ends_on, v_actor
    )
    RETURNING id INTO v_series_id;

    PERFORM private.attendance_generate_series_sessions(
        v_series_id, CURRENT_DATE + 90
    );

    RETURN v_series_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_list_sessions(
    p_from timestamptz DEFAULT NULL,
    p_to timestamptz DEFAULT NULL
)
RETURNS TABLE (
    session_id uuid,
    series_id uuid,
    session_type text,
    group_id uuid,
    group_name text,
    title text,
    location text,
    starts_at timestamptz,
    ends_at timestamptz,
    status text,
    expected_count bigint,
    attended_count bigint,
    visitor_count bigint,
    excused_count bigint
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_church_id uuid;
    v_series_id uuid;
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active church account is required.'
            USING ERRCODE = '42501';
    END IF;

    FOR v_series_id IN
        SELECT s.id
        FROM private.church_attendance_series AS s
        WHERE s.church_id = v_church_id
          AND s.is_active IS TRUE
          AND private.attendance_can_manage(
              s.church_id, s.group_id, s.session_type, auth.uid()
          )
    LOOP
        PERFORM private.attendance_generate_series_sessions(
            v_series_id, COALESCE(p_to::date, CURRENT_DATE + 90)
        );
    END LOOP;

    RETURN QUERY
    SELECT
        s.id,
        s.series_id,
        s.session_type,
        s.group_id,
        g.name,
        s.title,
        s.location,
        s.starts_at,
        s.ends_at,
        s.status,
        CASE
            WHEN s.session_type = 'service' THEN (
                SELECT pg_catalog.count(*)
                FROM public.profiles AS p
                WHERE p.church_id = s.church_id
                  AND p.status = 'active'
                  AND COALESCE(p.is_blocked, false) = false
            )
            ELSE (
                SELECT pg_catalog.count(DISTINCT roster.user_id)
                FROM (
                    SELECT gm.user_id
                    FROM public.group_members AS gm
                    WHERE gm.group_id = s.group_id
                      AND gm.status = 'approved'
                    UNION
                    SELECT owner_ids.user_id
                    FROM public.groups AS group_record
                    CROSS JOIN LATERAL (
                        VALUES
                            (group_record.created_by),
                            (group_record.leader_user_id),
                            (group_record.group_admin_user_id)
                    ) AS owner_ids(user_id)
                    WHERE group_record.id = s.group_id
                      AND owner_ids.user_id IS NOT NULL
                ) AS roster
                INNER JOIN public.profiles AS p ON p.id = roster.user_id
                WHERE p.church_id = s.church_id
                  AND p.status = 'active'
                  AND COALESCE(p.is_blocked, false) = false
            )
        END AS expected_count,
        (
            SELECT pg_catalog.count(*)
            FROM private.church_attendance_entries AS e
            WHERE e.session_id = s.id
              AND e.attendance_status IN ('present', 'late')
        ) AS attended_count,
        (
            SELECT pg_catalog.count(*)
            FROM private.church_attendance_entries AS e
            WHERE e.session_id = s.id
              AND e.attendee_type = 'visitor'
              AND e.attendance_status IN ('present', 'late')
        ) AS visitor_count,
        (
            SELECT pg_catalog.count(*)
            FROM private.church_attendance_entries AS e
            WHERE e.session_id = s.id
              AND e.attendance_status = 'excused'
        ) AS excused_count
    FROM private.church_attendance_sessions AS s
    LEFT JOIN public.groups AS g ON g.id = s.group_id
    WHERE s.church_id = v_church_id
      AND s.starts_at >= COALESCE(p_from, pg_catalog.statement_timestamp() - interval '30 days')
      AND s.starts_at <= COALESCE(p_to, pg_catalog.statement_timestamp() + interval '90 days')
      AND private.attendance_can_manage(
          s.church_id, s.group_id, s.session_type, auth.uid()
      )
    ORDER BY s.starts_at DESC
    LIMIT 160;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_get_roster(p_session_id uuid)
RETURNS TABLE (
    member_id uuid,
    entry_id uuid,
    attendee_type text,
    attendee_name text,
    attendee_contact text,
    member_role text,
    avatar_url text,
    attendance_status text,
    checked_in_at timestamptz,
    recorded_by uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
    SELECT *
      INTO v_session
      FROM private.church_attendance_sessions
     WHERE id = p_session_id;

    IF NOT FOUND OR NOT private.attendance_can_manage_session(p_session_id, auth.uid()) THEN
        RAISE EXCEPTION 'You are not authorized to view this attendance roster.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH roster_people AS (
        SELECT p.id, p.display_name, p.full_name, p.role, p.avatar_url
        FROM public.profiles AS p
        WHERE p.church_id = v_session.church_id
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false
          AND (
              v_session.session_type = 'service'
              OR EXISTS (
                  SELECT 1
                  FROM public.group_members AS gm
                  WHERE gm.group_id = v_session.group_id
                    AND gm.user_id = p.id
                    AND gm.status = 'approved'
              )
              OR EXISTS (
                  SELECT 1
                  FROM public.groups AS g
                  WHERE g.id = v_session.group_id
                    AND p.id IN (g.created_by, g.leader_user_id, g.group_admin_user_id)
              )
          )
    )
    SELECT
        rp.id,
        e.id,
        'member'::text,
        CASE
            WHEN rp.role = 'church_admin' THEN 'Church Admin'
            ELSE COALESCE(NULLIF(rp.display_name, ''), NULLIF(rp.full_name, ''), 'Member')
        END,
        NULL::text,
        rp.role,
        rp.avatar_url,
        COALESCE(e.attendance_status, 'unmarked'),
        e.checked_in_at,
        e.recorded_by
    FROM roster_people AS rp
    LEFT JOIN private.church_attendance_entries AS e
      ON e.session_id = v_session.id
     AND e.member_id = rp.id
    UNION ALL
    SELECT
        NULL::uuid,
        e.id,
        'visitor'::text,
        e.visitor_name,
        e.visitor_contact,
        'visitor'::text,
        NULL::text,
        e.attendance_status,
        e.checked_in_at,
        e.recorded_by
    FROM private.church_attendance_entries AS e
    WHERE e.session_id = v_session.id
      AND e.attendee_type = 'visitor'
    ORDER BY 4;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_mark_member(
    p_session_id uuid,
    p_member_id uuid,
    p_status text DEFAULT 'present'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
    v_existing private.church_attendance_entries%ROWTYPE;
    v_entry_id uuid;
    v_actor uuid := auth.uid();
BEGIN
    IF p_status NOT IN ('present', 'late', 'excused', 'absent') THEN
        RAISE EXCEPTION 'Choose a valid attendance status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT *
      INTO v_session
      FROM private.church_attendance_sessions
     WHERE id = p_session_id
     FOR SHARE;

    IF NOT FOUND
       OR v_session.status <> 'open'
       OR NOT private.attendance_can_manage_session(p_session_id, v_actor) THEN
        RAISE EXCEPTION 'Check-in is not open or you are not authorized for this session.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS p
        WHERE p.id = p_member_id
          AND p.church_id = v_session.church_id
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false
          AND (
              v_session.session_type = 'service'
              OR EXISTS (
                  SELECT 1
                  FROM public.group_members AS gm
                  WHERE gm.group_id = v_session.group_id
                    AND gm.user_id = p.id
                    AND gm.status = 'approved'
              )
              OR EXISTS (
                  SELECT 1 FROM public.groups AS g
                  WHERE g.id = v_session.group_id
                    AND p.id IN (g.created_by, g.leader_user_id, g.group_admin_user_id)
              )
          )
    ) THEN
        RAISE EXCEPTION 'This person is not an active member of the selected attendance roster.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.church_attendance_entries (
        session_id, church_id, attendee_type, member_id,
        attendance_status, checked_in_at, recorded_by, updated_by
    )
    VALUES (
        v_session.id, v_session.church_id, 'member', p_member_id,
        p_status,
        CASE WHEN p_status IN ('present', 'late') THEN pg_catalog.clock_timestamp() ELSE NULL END,
        v_actor, v_actor
    )
    ON CONFLICT (session_id, member_id)
        WHERE attendee_type = 'member' AND member_id IS NOT NULL
    DO NOTHING
    RETURNING id INTO v_entry_id;

    IF v_entry_id IS NULL THEN
        SELECT *
          INTO v_existing
          FROM private.church_attendance_entries
         WHERE session_id = v_session.id
           AND member_id = p_member_id;

        RETURN jsonb_build_object(
            'status', 'already_recorded',
            'entry_id', v_existing.id,
            'attendance_status', v_existing.attendance_status
        );
    END IF;

    RETURN jsonb_build_object(
        'status', 'recorded',
        'entry_id', v_entry_id,
        'attendance_status', p_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_add_visitor(
    p_session_id uuid,
    p_visitor_name text,
    p_visitor_contact text DEFAULT NULL,
    p_contact_consent boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
    v_actor uuid := auth.uid();
    v_entry_id uuid;
BEGIN
    SELECT *
      INTO v_session
      FROM private.church_attendance_sessions
     WHERE id = p_session_id
     FOR SHARE;

    IF NOT FOUND
       OR v_session.status <> 'open'
       OR NOT private.attendance_can_manage_session(p_session_id, v_actor) THEN
        RAISE EXCEPTION 'Check-in is not open or you are not authorized for this session.'
            USING ERRCODE = '42501';
    END IF;

    IF p_visitor_name IS NULL OR length(btrim(p_visitor_name)) NOT BETWEEN 2 AND 120
       OR (p_visitor_contact IS NOT NULL AND length(p_visitor_contact) > 160)
       OR (NULLIF(btrim(COALESCE(p_visitor_contact, '')), '') IS NOT NULL
           AND p_contact_consent IS DISTINCT FROM TRUE) THEN
        RAISE EXCEPTION 'Enter a visitor name and an optional valid contact detail.'
            USING ERRCODE = '22023';
    END IF;

    BEGIN
        INSERT INTO private.church_attendance_entries (
            session_id, church_id, attendee_type, visitor_name, visitor_contact,
            visitor_contact_consent, attendance_status, checked_in_at, recorded_by, updated_by
        )
        VALUES (
            v_session.id, v_session.church_id, 'visitor', btrim(p_visitor_name),
            NULLIF(btrim(COALESCE(p_visitor_contact, '')), ''), COALESCE(p_contact_consent, false),
            'present', pg_catalog.clock_timestamp(), v_actor, v_actor
        )
        RETURNING id INTO v_entry_id;
    EXCEPTION WHEN unique_violation THEN
        RETURN jsonb_build_object(
            'status', 'possible_duplicate',
            'message', 'A visitor with this contact detail is already recorded for this session.'
        );
    END;

    RETURN jsonb_build_object('status', 'recorded', 'entry_id', v_entry_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_correct_entry(
    p_entry_id uuid,
    p_new_status text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_entry private.church_attendance_entries%ROWTYPE;
    v_actor uuid := auth.uid();
BEGIN
    IF p_new_status NOT IN ('present', 'late', 'excused', 'absent')
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'A valid status and correction reason are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT e.*
      INTO v_entry
      FROM private.church_attendance_entries AS e
     WHERE e.id = p_entry_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.attendance_can_manage_session(v_entry.session_id, v_actor) THEN
        RAISE EXCEPTION 'You are not authorized to correct this attendance record.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.church_attendance_audit (
        entry_id, session_id, changed_by, old_status, new_status, reason
    )
    VALUES (
        v_entry.id, v_entry.session_id, v_actor,
        v_entry.attendance_status, p_new_status, btrim(p_reason)
    );

    UPDATE private.church_attendance_entries
       SET attendance_status = p_new_status,
           checked_in_at = CASE
               WHEN p_new_status IN ('present', 'late')
                   THEN COALESCE(checked_in_at, pg_catalog.clock_timestamp())
               ELSE NULL
           END,
           updated_by = v_actor,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_entry.id;

    RETURN jsonb_build_object(
        'status', 'corrected',
        'entry_id', v_entry.id,
        'old_status', v_entry.attendance_status,
        'new_status', p_new_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_set_session_status(
    p_session_id uuid,
    p_new_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
    IF p_new_status NOT IN ('open', 'closed', 'cancelled') THEN
        RAISE EXCEPTION 'Choose Open, Closed or Cancelled.'
            USING ERRCODE = '22023';
    END IF;

    SELECT *
      INTO v_session
      FROM private.church_attendance_sessions
     WHERE id = p_session_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.attendance_can_manage_session(p_session_id, auth.uid()) THEN
        RAISE EXCEPTION 'You are not authorized to update this attendance session.'
            USING ERRCODE = '42501';
    END IF;

    IF v_session.status = p_new_status THEN
        RETURN jsonb_build_object('status', 'unchanged', 'session_id', v_session.id);
    END IF;

    IF NOT (
        (v_session.status = 'scheduled' AND p_new_status IN ('open', 'cancelled'))
        OR (v_session.status = 'open' AND p_new_status IN ('closed', 'cancelled'))
    ) THEN
        RAISE EXCEPTION 'This session can no longer change from % to %.',
            v_session.status, p_new_status
            USING ERRCODE = '55000';
    END IF;

    UPDATE private.church_attendance_sessions
       SET status = p_new_status,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_session_id;

    RETURN jsonb_build_object('status', 'updated', 'session_id', p_session_id, 'new_status', p_new_status);
END;
$function$;

-- Restrict helper functions and expose only the authenticated RPC surface.
REVOKE ALL ON FUNCTION private.attendance_can_manage(uuid, uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.attendance_can_manage_session(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.attendance_generate_series_sessions(uuid, date) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.attendance_bootstrap() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_list_groups() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_create_series(text, uuid, text, text, text, smallint, time, smallint, smallint, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_list_sessions(timestamptz, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_get_roster(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_mark_member(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_add_visitor(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_correct_entry(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.attendance_set_session_status(uuid, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.attendance_bootstrap() TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_list_groups() TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_create_series(text, uuid, text, text, text, smallint, time, smallint, smallint, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_list_sessions(timestamptz, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_get_roster(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_mark_member(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_add_visitor(uuid, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_correct_entry(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_session_status(uuid, text) TO authenticated;

COMMENT ON FUNCTION public.attendance_create_series(text, uuid, text, text, text, smallint, time, smallint, smallint, date, date) IS
    'Creates a recurring local-time service or group schedule and safely generates dated sessions for the next 90 days.';
COMMENT ON FUNCTION public.attendance_mark_member(uuid, uuid, text) IS
    'Records one member attendance status once per session. Existing records require an audited correction.';
COMMENT ON FUNCTION public.attendance_add_visitor(uuid, text, text, boolean) IS
    'Adds a visitor to an open session. A contact detail may be supplied to prevent duplicate records for the same session.';
COMMENT ON FUNCTION public.attendance_correct_entry(uuid, text, text) IS
    'Changes a prior member or visitor attendance status and writes an append-only reasoned audit record.';
