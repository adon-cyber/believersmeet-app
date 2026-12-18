-- P1-G: audit aggregate attendance-report CSV exports without recording report contents or PII.
-- Candidate source only. Not applied to shared Staging or Production.

BEGIN;

CREATE TABLE IF NOT EXISTS private.church_report_export_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    report_type text NOT NULL CHECK (
        report_type IN ('attendance', 'visitor_followup', 'my_visitor_followup')
    ),
    period_start timestamptz NOT NULL,
    period_end timestamptz NOT NULL,
    row_count integer NOT NULL CHECK (row_count BETWEEN 0 AND 10000),
    exported_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT church_report_export_period_chk CHECK (period_end > period_start)
);

CREATE INDEX IF NOT EXISTS church_report_export_audit_scope_idx
    ON private.church_report_export_audit_log(church_id, exported_at DESC);

ALTER TABLE private.church_report_export_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.church_report_export_audit_log
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.record_attendance_report_export(
    p_church_id uuid,
    p_from timestamptz,
    p_to timestamptz,
    p_session_type text DEFAULT NULL,
    p_row_count integer DEFAULT 1
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and church scope are required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days'
       OR p_row_count IS NULL OR p_row_count NOT BETWEEN 0 AND 10000 THEN
        RAISE EXCEPTION 'Invalid attendance export period or row count.'
            USING ERRCODE = '22023';
    END IF;

    IF p_session_type IS NOT NULL
       AND p_session_type NOT IN ('church_service', 'small_group') THEN
        RAISE EXCEPTION 'Invalid attendance session type.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT (
        private.can_manage_attendance(p_church_id, NULL, 'church_service')
        OR EXISTS (
            SELECT 1
              FROM public.groups g
             WHERE g.church_id = p_church_id
               AND private.can_manage_attendance(p_church_id, g.id, 'small_group')
        )
    ) THEN
        RAISE EXCEPTION 'You are not authorized to export attendance reports for this church.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.church_report_export_audit_log (
        church_id, actor_profile_id, report_type,
        period_start, period_end, row_count
    ) VALUES (
        p_church_id, v_actor, 'attendance', p_from, p_to, p_row_count
    );
END;
$function$;

ALTER FUNCTION public.record_attendance_report_export(uuid, timestamptz, timestamptz, text, integer)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_attendance_report_export(uuid, timestamptz, timestamptz, text, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_attendance_report_export(uuid, timestamptz, timestamptz, text, integer)
    TO authenticated;

COMMENT ON TABLE private.church_report_export_audit_log IS
    'Append-only metadata for aggregate church report exports. Never store export contents, visitor contacts or operational notes.';
COMMENT ON FUNCTION public.record_attendance_report_export(uuid, timestamptz, timestamptz, text, integer) IS
    'Records metadata for an authorised aggregate attendance CSV export; no report data or PII is stored.';

NOTIFY pgrst, 'reload schema';

COMMIT;
