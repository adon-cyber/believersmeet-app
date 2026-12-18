-- Prevent manual attendance or visitor-count changes after a session is cancelled.
-- Forward-only candidate migration for PR #47. Do not apply to shared Staging or Production
-- until the parent integration and release gates have been approved.

BEGIN;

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

    -- Cancellation is terminal. Keep this check after authorization to avoid
    -- exposing session state to callers who cannot manage the attendance scope.
    IF v_session.status='cancelled' THEN
        RAISE EXCEPTION 'Cancelled attendance sessions cannot be changed.' USING ERRCODE='55000';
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

    -- Cancellation is terminal; reject the write before any row or audit change.
    IF v_session.status='cancelled' THEN
        RAISE EXCEPTION 'Visitor counts cannot be changed for cancelled sessions.' USING ERRCODE='55000';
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

ALTER FUNCTION public.attendance_mark_member(uuid,uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.attendance_set_visitor_count(uuid,integer,text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text)
    TO authenticated;

COMMENT ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) IS
    'Marks or corrects attendance for an authorised non-cancelled session; cancelled sessions are immutable.';
COMMENT ON FUNCTION public.attendance_set_visitor_count(uuid,integer,text) IS
    'Sets anonymous visitor count for an authorised non-cancelled session; cancelled sessions are immutable.';

NOTIFY pgrst, 'reload schema';

COMMIT;
