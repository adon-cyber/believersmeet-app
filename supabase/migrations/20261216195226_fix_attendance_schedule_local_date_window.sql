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
    v_local_today date;
    v_day date;
    v_start_at timestamptz;
    v_inserted integer;
    v_total integer := 0;
    v_until date;
BEGIN
    SELECT s.* INTO v_schedule
      FROM private.church_attendance_schedules s
     WHERE s.id = p_schedule_id
       AND s.is_active = true;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Attendance schedule not found or inactive.'
            USING ERRCODE = 'P0002';
    END IF;

    IF p_days_forward IS NULL OR p_days_forward NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Session generation window must be between 1 and 120 days.'
            USING ERRCODE = '22023';
    END IF;

    -- Use the church schedule's local calendar date, not the database date.
    -- Capture it once so both generation-window boundaries use the same date.
    v_local_today := (
        pg_catalog.statement_timestamp()
        AT TIME ZONE v_schedule.time_zone
    )::date;

    v_until := LEAST(
        COALESCE(v_schedule.ends_on, v_local_today + p_days_forward),
        v_local_today + p_days_forward
    );

    FOR v_day IN
        SELECT series_day::date
          FROM pg_catalog.generate_series(
              GREATEST(v_schedule.starts_on, v_local_today)::timestamp,
              v_until::timestamp,
              interval '1 day'
          ) AS series_day
         WHERE EXTRACT(DOW FROM series_day)::integer = v_schedule.day_of_week
           AND (
               ((series_day::date - v_schedule.starts_on) / 7)
               % v_schedule.recurrence_interval_weeks
           ) = 0
    LOOP
        v_start_at := (v_day + v_schedule.local_start_time)
            AT TIME ZONE v_schedule.time_zone;

        INSERT INTO private.church_attendance_sessions(
            schedule_id,
            church_id,
            group_id,
            session_type,
            title,
            location,
            starts_at,
            ends_at,
            checkin_opens_at,
            checkin_closes_at,
            status,
            created_by
        )
        VALUES(
            v_schedule.id,
            v_schedule.church_id,
            v_schedule.group_id,
            v_schedule.session_type,
            v_schedule.title,
            v_schedule.location,
            v_start_at,
            v_start_at + pg_catalog.make_interval(mins => v_schedule.duration_minutes),
            v_start_at - interval '60 minutes',
            v_start_at
                + pg_catalog.make_interval(mins => v_schedule.duration_minutes)
                + interval '120 minutes',
            'scheduled',
            v_schedule.created_by
        )
        ON CONFLICT (schedule_id, starts_at)
            WHERE schedule_id IS NOT NULL
        DO NOTHING;

        GET DIAGNOSTICS v_inserted = ROW_COUNT;
        v_total := v_total + v_inserted;
    END LOOP;

    RETURN v_total;
END;
$function$;

NOTIFY pgrst, 'reload schema';
