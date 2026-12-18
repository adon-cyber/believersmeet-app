-- P1-G: aggregate-only church attendance reporting.
-- Candidate source only. This migration is not applied to shared Staging or Production.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_church_attendance_report(
    p_church_id uuid,
    p_from timestamptz,
    p_to timestamptz,
    p_session_type text DEFAULT NULL
)
RETURNS TABLE (
    session_count bigint,
    church_service_sessions bigint,
    small_group_sessions bigint,
    present_count bigint,
    late_count bigint,
    excused_count bigint,
    absent_count bigint,
    anonymous_visitor_count bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and church scope are required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days' THEN
        RAISE EXCEPTION 'Choose an ordered attendance reporting window of no more than 180 days.'
            USING ERRCODE = '22023';
    END IF;

    IF p_session_type IS NOT NULL
       AND p_session_type NOT IN ('church_service', 'small_group') THEN
        RAISE EXCEPTION 'Choose a church service, small group or all session types.'
            USING ERRCODE = '22023';
    END IF;

    -- Verify that the caller manages at least one attendance scope in this
    -- approved church. Results below are still filtered session by session.
    IF NOT (
        private.can_manage_attendance(p_church_id, NULL, 'church_service')
        OR EXISTS (
            SELECT 1
              FROM public.groups g
             WHERE g.church_id = p_church_id
               AND private.can_manage_attendance(p_church_id, g.id, 'small_group')
        )
    ) THEN
        RAISE EXCEPTION 'You are not authorized to view attendance reports for this church.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH permitted_sessions AS (
        SELECT s.id, s.session_type, s.visitor_count
          FROM private.church_attendance_sessions s
         WHERE s.church_id = p_church_id
           AND s.starts_at >= p_from
           AND s.starts_at < p_to
           AND (p_session_type IS NULL OR s.session_type = p_session_type)
           AND private.can_manage_attendance(
                s.church_id, s.group_id, s.session_type
           )
    )
    SELECT
        (SELECT pg_catalog.count(*) FROM permitted_sessions),
        (SELECT pg_catalog.count(*) FROM permitted_sessions
          WHERE session_type = 'church_service'),
        (SELECT pg_catalog.count(*) FROM permitted_sessions
          WHERE session_type = 'small_group'),
        (SELECT pg_catalog.count(*)
           FROM private.church_attendance_records r
           JOIN permitted_sessions s ON s.id = r.session_id
          WHERE r.attendance_status = 'present'),
        (SELECT pg_catalog.count(*)
           FROM private.church_attendance_records r
           JOIN permitted_sessions s ON s.id = r.session_id
          WHERE r.attendance_status = 'late'),
        (SELECT pg_catalog.count(*)
           FROM private.church_attendance_records r
           JOIN permitted_sessions s ON s.id = r.session_id
          WHERE r.attendance_status = 'excused'),
        (SELECT pg_catalog.count(*)
           FROM private.church_attendance_records r
           JOIN permitted_sessions s ON s.id = r.session_id
          WHERE r.attendance_status = 'absent'),
        COALESCE(
            (SELECT pg_catalog.sum(s.visitor_count)::bigint
               FROM permitted_sessions s),
            0::bigint
        );
END;
$function$;

ALTER FUNCTION public.get_church_attendance_report(uuid, timestamptz, timestamptz, text)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_church_attendance_report(uuid, timestamptz, timestamptz, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_attendance_report(uuid, timestamptz, timestamptz, text)
    TO authenticated;

COMMENT ON FUNCTION public.get_church_attendance_report(uuid, timestamptz, timestamptz, text) IS
    'Returns aggregate service/group attendance counts only for sessions the caller is authorised to manage. Anonymous visitor counts remain separate from member attendance.';

NOTIFY pgrst, 'reload schema';

COMMIT;
