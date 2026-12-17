-- P1-G: audit aggregate visitor/follow-up CSV exports without storing PII or report contents.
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

CREATE OR REPLACE FUNCTION public.record_visitor_report_export(
    p_report_type text,
    p_from timestamptz,
    p_to timestamptz,
    p_row_count integer DEFAULT 1
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_actor IS NULL OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active church account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days'
       OR p_row_count IS NULL OR p_row_count NOT BETWEEN 0 AND 10000 THEN
        RAISE EXCEPTION 'Invalid visitor export period or row count.'
            USING ERRCODE = '22023';
    END IF;

    IF p_report_type = 'visitor_followup' THEN
        IF NOT private.can_manage_church_visitors(v_church_id) THEN
            RAISE EXCEPTION 'Only an authorised Church Admin may export church visitor aggregates.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF p_report_type = 'my_visitor_followup' THEN
        IF public.is_platform_admin(v_actor)
           OR NOT private.church_has_subscription_entitlement(
                v_church_id, pg_catalog.statement_timestamp()
           ) THEN
            RAISE EXCEPTION 'This account is not authorised to export assigned follow-up aggregates.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        RAISE EXCEPTION 'Choose a supported visitor report type.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.church_report_export_audit_log (
        church_id, actor_profile_id, report_type,
        period_start, period_end, row_count
    ) VALUES (
        v_church_id, v_actor, p_report_type, p_from, p_to, p_row_count
    );
END;
$function$;

ALTER FUNCTION public.record_visitor_report_export(text, timestamptz, timestamptz, integer)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_visitor_report_export(text, timestamptz, timestamptz, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_visitor_report_export(text, timestamptz, timestamptz, integer)
    TO authenticated;

COMMENT ON FUNCTION public.record_visitor_report_export(text, timestamptz, timestamptz, integer) IS
    'Records metadata for an authorised aggregate visitor/follow-up CSV export; no report data or PII is stored.';

COMMIT;
