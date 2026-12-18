-- BelieversMeet P1 forward-only Staging rollout.
-- Consolidates the reviewed P1 visitor, attendance reporting and safeguards in dependency order.
-- Applied only to project namosoubpvwbspuczzqj (BelieversMeet-Staging) as migration version 20261218083549.

BEGIN;

-- Source: supabase/migrations/20261216195226_fix_attendance_schedule_local_date_window.sql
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

-- Source: supabase/migrations/20261216190000_church_visitor_management_foundation.sql
-- P1 visitor-management foundation.
-- Source-only until an explicitly reviewed Staging rollout is approved.
-- Existing church attendance tables are intentionally not modified.

CREATE TABLE private.church_visitor_intake_settings (
    church_id uuid PRIMARY KEY
        REFERENCES public.churches(id) ON DELETE CASCADE,
    intake_enabled boolean NOT NULL DEFAULT false,
    consent_version text,
    consent_text text,
    retention_days integer,
    enabled_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    enabled_at timestamptz,
    updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_intake_settings_consent_version_chk
        CHECK (consent_version IS NULL OR
            (consent_version = pg_catalog.btrim(consent_version)
             AND pg_catalog.length(consent_version) BETWEEN 1 AND 40)),
    CONSTRAINT church_visitor_intake_settings_consent_text_chk
        CHECK (consent_text IS NULL OR
            (consent_text = pg_catalog.btrim(consent_text)
             AND pg_catalog.length(consent_text) BETWEEN 40 AND 2000)),
    CONSTRAINT church_visitor_intake_settings_retention_chk
        CHECK (retention_days IS NULL OR retention_days BETWEEN 30 AND 3650),
    CONSTRAINT church_visitor_intake_settings_enabled_chk
        CHECK (
            intake_enabled IS FALSE
            OR (
                consent_version IS NOT NULL
                AND consent_text IS NOT NULL
                AND retention_days IS NOT NULL
                AND enabled_by IS NOT NULL
                AND enabled_at IS NOT NULL
            )
        )
);

CREATE TABLE private.church_visitor_retention_control (
    singleton_id boolean PRIMARY KEY DEFAULT true CHECK (singleton_id IS TRUE),
    last_success_at timestamptz,
    last_anonymized_count integer NOT NULL DEFAULT 0,
    job_name text NOT NULL DEFAULT 'believersmeet-church-visitor-retention',
    cron_expression text NOT NULL DEFAULT '15 23 * * *',
    cron_timezone text NOT NULL DEFAULT 'GMT',
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_retention_count_chk CHECK (last_anonymized_count >= 0)
);

INSERT INTO private.church_visitor_retention_control (singleton_id)
VALUES (true)
ON CONFLICT (singleton_id) DO NOTHING;

CREATE TABLE private.church_visitors (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    display_name text NOT NULL,
    email text,
    phone text,
    preferred_contact_method text,
    consent_purpose text NOT NULL DEFAULT 'church_welcome_followup',
    consent_version text NOT NULL,
    consent_given_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    consent_withdrawn_at timestamptz,
    capture_source text NOT NULL,
    source_event_id uuid REFERENCES public.events(id) ON DELETE SET NULL,
    created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    intake_idempotency_key uuid,
    linked_profile_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    linked_at timestamptz,
    linked_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    retention_anonymized_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitors_display_name_chk
        CHECK (
            display_name = pg_catalog.btrim(display_name)
            AND pg_catalog.length(display_name) BETWEEN 2 AND 120
            AND display_name !~ '[[:cntrl:]]'
        ),
    CONSTRAINT church_visitors_email_chk
        CHECK (
            email IS NULL
            OR (
                email = pg_catalog.lower(pg_catalog.btrim(email))
                AND pg_catalog.length(email) BETWEEN 3 AND 254
                AND email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
            )
        ),
    CONSTRAINT church_visitors_phone_chk
        CHECK (
            phone IS NULL
            OR (
                phone = pg_catalog.btrim(phone)
                AND pg_catalog.length(phone) BETWEEN 7 AND 25
                AND phone ~ '^\+?[0-9(). -]+$'
                AND phone ~ '[0-9]{7}'
            )
        ),
    CONSTRAINT church_visitors_contact_chk
        CHECK (
            consent_withdrawn_at IS NOT NULL
            OR retention_anonymized_at IS NOT NULL
            OR (
                (email IS NOT NULL OR phone IS NOT NULL)
                AND (
                    (preferred_contact_method = 'email' AND email IS NOT NULL)
                    OR
                    (preferred_contact_method = 'phone' AND phone IS NOT NULL)
                )
            )
        ),
    CONSTRAINT church_visitors_preferred_contact_chk
        CHECK (
            consent_withdrawn_at IS NOT NULL
            OR retention_anonymized_at IS NOT NULL
            OR preferred_contact_method IN ('email', 'phone')
        ),
    CONSTRAINT church_visitors_withdrawn_contact_cleared_chk
        CHECK (
            consent_withdrawn_at IS NULL
            OR (email IS NULL AND phone IS NULL AND preferred_contact_method IS NULL)
        ),
    CONSTRAINT church_visitors_consent_purpose_chk
        CHECK (consent_purpose = 'church_welcome_followup'),
    CONSTRAINT church_visitors_consent_version_chk
        CHECK (
            consent_version = pg_catalog.btrim(consent_version)
            AND pg_catalog.length(consent_version) BETWEEN 1 AND 40
        ),
    CONSTRAINT church_visitors_capture_source_chk
        CHECK (capture_source IN ('church_qr', 'public_church', 'event_referral', 'staff_assisted')),
    CONSTRAINT church_visitors_linked_chk
        CHECK (
            (linked_profile_id IS NULL AND linked_at IS NULL AND linked_by IS NULL)
            OR
            (linked_profile_id IS NOT NULL AND linked_at IS NOT NULL AND linked_by IS NOT NULL)
        ),
    CONSTRAINT church_visitors_retention_chk
        CHECK (retention_anonymized_at IS NULL OR
               (email IS NULL AND phone IS NULL AND preferred_contact_method IS NULL))
);

ALTER TABLE private.church_visitors
    ADD CONSTRAINT church_visitors_church_id_id_key UNIQUE (church_id, id);

CREATE TABLE private.church_visitor_visits (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    visitor_id uuid NOT NULL,
    attendance_session_id uuid
        REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT,
    source_event_id uuid
        REFERENCES public.events(id) ON DELETE RESTRICT,
    visit_type text NOT NULL,
    visited_at timestamptz NOT NULL,
    recorded_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_visits_visitor_fk
        FOREIGN KEY (church_id, visitor_id)
        REFERENCES private.church_visitors(church_id, id) ON DELETE CASCADE,
    CONSTRAINT church_visitor_visits_type_chk
        CHECK (visit_type IN ('service', 'event', 'other')),
    CONSTRAINT church_visitor_visits_source_chk
        CHECK (
            (visit_type = 'service'
             AND attendance_session_id IS NOT NULL
             AND source_event_id IS NULL)
            OR
            (visit_type = 'event'
             AND attendance_session_id IS NULL
             AND source_event_id IS NOT NULL)
            OR
            (visit_type = 'other'
             AND attendance_session_id IS NULL
             AND source_event_id IS NULL)
        )
);

CREATE TABLE private.church_visitor_assignments (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    visitor_id uuid NOT NULL,
    assigned_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assigned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    status text NOT NULL DEFAULT 'active',
    due_at timestamptz,
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    completed_at timestamptz,
    revoked_at timestamptz,
    revoked_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_assignments_visitor_fk
        FOREIGN KEY (church_id, visitor_id)
        REFERENCES private.church_visitors(church_id, id) ON DELETE CASCADE,
    CONSTRAINT church_visitor_assignments_status_chk
        CHECK (status IN ('active', 'completed', 'declined', 'revoked')),
    CONSTRAINT church_visitor_assignments_due_chk
        CHECK (due_at IS NULL OR due_at > assigned_at),
    CONSTRAINT church_visitor_assignments_lifecycle_chk
        CHECK (
            (status = 'active' AND completed_at IS NULL AND revoked_at IS NULL)
            OR
            (status = 'completed' AND completed_at IS NOT NULL AND revoked_at IS NULL)
            OR
            (status = 'declined' AND completed_at IS NOT NULL AND revoked_at IS NULL)
            OR
            (status = 'revoked' AND revoked_at IS NOT NULL)
        )
);

CREATE TABLE private.church_visitor_followup_log (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    visitor_id uuid,
    assignment_id uuid
        REFERENCES private.church_visitor_assignments(id) ON DELETE SET NULL,
    actor_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    action_type text NOT NULL,
    contact_method text,
    outcome text,
    next_follow_up_at timestamptz,
    operational_note text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_followup_log_action_chk
        CHECK (action_type IN (
            'assigned', 'reassigned', 'follow_up_scheduled',
            'contact_attempted', 'contacted', 'meeting_scheduled',
            'completed', 'declined', 'assignment_revoked',
            'consent_withdrawn', 'retention_anonymized'
        )),
    CONSTRAINT church_visitor_followup_log_contact_chk
        CHECK (contact_method IS NULL OR contact_method IN ('phone', 'email', 'in_person', 'message', 'other')),
    CONSTRAINT church_visitor_followup_log_note_chk
        CHECK (operational_note IS NULL OR pg_catalog.length(operational_note) <= 500),
    CONSTRAINT church_visitor_followup_log_outcome_chk
        CHECK (outcome IS NULL OR outcome IN (
            'awaiting_contact', 'attempted_no_answer', 'contacted',
            'meeting_scheduled', 'follow_up_required', 'completed',
            'declined', 'invalid_contact', 'not_interested'
        ))
);

CREATE TABLE private.church_visitor_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    visitor_id uuid,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    action text NOT NULL,
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_audit_action_chk
        CHECK (action IN (
            'intake_submitted', 'staff_record_created',
            'assignment_created', 'assignment_reassigned',
            'followup_recorded', 'visit_recorded',
            'member_linked', 'consent_withdrawn',
            'retention_anonymized'
        )),
    CONSTRAINT church_visitor_audit_reason_chk
        CHECK (reason IS NULL OR pg_catalog.length(reason) <= 250),
    CONSTRAINT church_visitor_audit_metadata_chk
        CHECK (
            pg_catalog.jsonb_typeof(metadata) = 'object'
            AND NOT (metadata ?| ARRAY['display_name','email','phone','contact_detail','address'])
        )
);

CREATE TABLE private.church_visitor_intake_rate_limits (
    ip_fingerprint text PRIMARY KEY,
    window_started_at timestamptz NOT NULL,
    attempt_count integer NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_intake_rate_limits_fingerprint_chk
        CHECK (ip_fingerprint ~ '^[0-9a-f]{64}$'),
    CONSTRAINT church_visitor_intake_rate_limits_count_chk
        CHECK (attempt_count BETWEEN 1 AND 8)
);

CREATE UNIQUE INDEX church_visitors_idempotency_uidx
    ON private.church_visitors (church_id, intake_idempotency_key)
    WHERE intake_idempotency_key IS NOT NULL;
CREATE UNIQUE INDEX church_visitors_linked_profile_uidx
    ON private.church_visitors (church_id, linked_profile_id)
    WHERE linked_profile_id IS NOT NULL;
CREATE INDEX church_visitors_church_created_idx
    ON private.church_visitors (church_id, created_at DESC);
CREATE INDEX church_visitors_church_email_idx
    ON private.church_visitors (church_id, email)
    WHERE email IS NOT NULL AND consent_withdrawn_at IS NULL
      AND retention_anonymized_at IS NULL;
CREATE INDEX church_visitors_church_phone_idx
    ON private.church_visitors (church_id, phone)
    WHERE phone IS NOT NULL AND consent_withdrawn_at IS NULL
      AND retention_anonymized_at IS NULL;
CREATE INDEX church_visitor_visits_visitor_time_idx
    ON private.church_visitor_visits (visitor_id, visited_at DESC);
CREATE UNIQUE INDEX church_visitor_visits_session_uidx
    ON private.church_visitor_visits (visitor_id, attendance_session_id)
    WHERE attendance_session_id IS NOT NULL;
CREATE UNIQUE INDEX church_visitor_visits_event_uidx
    ON private.church_visitor_visits (visitor_id, source_event_id)
    WHERE source_event_id IS NOT NULL;
CREATE UNIQUE INDEX church_visitor_assignments_active_visitor_uidx
    ON private.church_visitor_assignments (visitor_id)
    WHERE status = 'active';
CREATE INDEX church_visitor_assignments_assignee_idx
    ON private.church_visitor_assignments (assigned_profile_id, due_at)
    WHERE status = 'active';
CREATE INDEX church_visitor_followup_log_visitor_idx
    ON private.church_visitor_followup_log (visitor_id, created_at DESC);

ALTER TABLE private.church_visitor_intake_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_retention_control ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitors ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_visits ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_followup_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.church_visitor_intake_rate_limits ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.church_visitor_intake_settings,
    private.church_visitor_retention_control,
    private.church_visitors,
    private.church_visitor_visits,
    private.church_visitor_assignments,
    private.church_visitor_followup_log,
    private.church_visitor_audit_log,
    private.church_visitor_intake_rate_limits
FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.church_visitor_retention_control IS
    'Single-row heartbeat and schedule metadata for automatic visitor retention anonymisation. A stale heartbeat blocks new intake.';
COMMENT ON TABLE private.church_visitors IS
    'Private church-owned visitor records. An identifiable record exists only after affirmative welcome/follow-up consent.';
COMMENT ON TABLE private.church_visitor_visits IS
    'Identified visitor visit history. Anonymous attendance remains in the existing attendance session visitor_count.';
COMMENT ON TABLE private.church_visitor_assignments IS
    'Per-visitor assignment grants. An assigned worker receives access only to the visitor assigned to their profile.';
COMMENT ON TABLE private.church_visitor_followup_log IS
    'Operational visitor follow-up history. Do not store counselling, safeguarding, welfare, medical or other sensitive case notes.';
COMMENT ON TABLE private.church_visitor_audit_log IS
    'Audit history for visitor data access and lifecycle actions. Metadata must not contain names or contact details.';
COMMENT ON TABLE private.church_visitor_intake_settings IS
    'Church opt-in settings for public visitor intake. Disabled until consent text and a retention policy are approved.';

CREATE OR REPLACE FUNCTION private.can_manage_church_visitors(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS p
              JOIN public.churches AS c
                ON c.id = p.church_id
             WHERE p.id = auth.uid()
               AND p.church_id = p_church_id
               AND p.role = 'church_admin'
               AND NOT public.is_platform_admin(p.id)
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) IS FALSE
               AND c.status = 'approved'
               AND private.church_has_subscription_entitlement(
                    p_church_id, pg_catalog.statement_timestamp()
               )
       );
$function$;
ALTER FUNCTION private.can_manage_church_visitors(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_manage_church_visitors(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor(p_visitor_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_visitor_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.church_visitors AS v
              JOIN public.churches AS c
                ON c.id = v.church_id
              JOIN public.profiles AS p
                ON p.id = auth.uid()
               AND p.church_id = v.church_id
              JOIN private.church_visitor_assignments AS a
                ON a.church_id = v.church_id
               AND a.visitor_id = v.id
               AND a.assigned_profile_id = p.id
               AND a.status = 'active'
             WHERE v.id = p_visitor_id
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) IS FALSE
               AND p.is_verified IS TRUE
               AND p.role NOT IN ('super_admin', 'super-admin')
               AND NOT public.is_platform_admin(p.id)
               AND c.status = 'approved'
               AND private.church_has_subscription_entitlement(
                    v.church_id, pg_catalog.statement_timestamp()
               )
       );
$function$;
ALTER FUNCTION private.can_access_assigned_church_visitor(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_assigned_church_visitor(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.configure_church_visitor_intake(
    p_intake_enabled boolean,
    p_consent_version text,
    p_consent_text text,
    p_retention_days integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_retention_last_run_at timestamptz;
    v_version text := NULLIF(pg_catalog.btrim(COALESCE(p_consent_version, '')), '');
    v_text text := NULLIF(pg_catalog.btrim(COALESCE(p_consent_text, '')), '');
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_actor IS NULL OR v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may configure visitor intake for their church.'
            USING ERRCODE = '42501';
    END IF;

    IF p_intake_enabled IS NULL THEN
        RAISE EXCEPTION 'Choose whether visitor intake is enabled or disabled.'
            USING ERRCODE = '22023';
    END IF;

    IF v_version IS NULL OR pg_catalog.length(v_version) > 40
       OR v_text IS NULL OR pg_catalog.length(v_text) NOT BETWEEN 40 AND 2000
       OR p_retention_days IS NULL OR p_retention_days NOT BETWEEN 30 AND 3650 THEN
        RAISE EXCEPTION 'Set consent wording, a consent version and a retention period between 30 and 3650 days.'
            USING ERRCODE = '22023';
    END IF;

    IF p_intake_enabled IS TRUE THEN
        SELECT last_success_at INTO v_retention_last_run_at
          FROM private.church_visitor_retention_control
         WHERE singleton_id IS TRUE;
        IF v_retention_last_run_at IS NULL
           OR v_retention_last_run_at < pg_catalog.clock_timestamp() - INTERVAL '36 hours' THEN
            RAISE EXCEPTION 'Visitor intake cannot be enabled because the automatic retention job has not reported a successful run in the last 36 hours.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    INSERT INTO private.church_visitor_intake_settings (
        church_id, intake_enabled, consent_version, consent_text,
        retention_days, enabled_by, enabled_at, updated_by, updated_at
    )
    VALUES (
        v_church_id, p_intake_enabled, v_version, v_text,
        p_retention_days,
        CASE WHEN p_intake_enabled THEN v_actor ELSE NULL END,
        CASE WHEN p_intake_enabled THEN pg_catalog.clock_timestamp() ELSE NULL END,
        v_actor, pg_catalog.clock_timestamp()
    )
    ON CONFLICT (church_id) DO UPDATE
       SET intake_enabled = EXCLUDED.intake_enabled,
           consent_version = EXCLUDED.consent_version,
           consent_text = EXCLUDED.consent_text,
           retention_days = EXCLUDED.retention_days,
           enabled_by = CASE WHEN EXCLUDED.intake_enabled THEN EXCLUDED.enabled_by ELSE NULL END,
           enabled_at = CASE WHEN EXCLUDED.intake_enabled THEN EXCLUDED.enabled_at ELSE NULL END,
           updated_by = EXCLUDED.updated_by,
           updated_at = EXCLUDED.updated_at;

    RETURN pg_catalog.jsonb_build_object(
        'church_id', v_church_id,
        'intake_enabled', p_intake_enabled,
        'consent_version', v_version,
        'retention_days', p_retention_days
    );
END;
$function$;
ALTER FUNCTION public.configure_church_visitor_intake(boolean, text, text, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.configure_church_visitor_intake(boolean, text, text, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.configure_church_visitor_intake(boolean, text, text, integer)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_intake_settings()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_result jsonb;
    v_retention_last_run_at timestamptz;
    v_retention_ready boolean := false;
    v_schedule text := '15 23 * * *';
    v_timezone text := 'GMT';
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_actor IS NULL OR v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may view visitor intake settings.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.last_success_at, c.cron_expression, c.cron_timezone
      INTO v_retention_last_run_at, v_schedule, v_timezone
      FROM private.church_visitor_retention_control c
     WHERE c.singleton_id IS TRUE;
    v_retention_ready := v_retention_last_run_at IS NOT NULL
        AND v_retention_last_run_at >= pg_catalog.clock_timestamp() - INTERVAL '36 hours';

    SELECT pg_catalog.jsonb_build_object(
        'church_id', s.church_id,
        'intake_enabled', s.intake_enabled,
        'consent_version', s.consent_version,
        'consent_text', s.consent_text,
        'retention_days', s.retention_days,
        'enabled_at', s.enabled_at,
        'updated_at', s.updated_at
    )
      INTO v_result
      FROM private.church_visitor_intake_settings s
     WHERE s.church_id = v_church_id;

    RETURN COALESCE(
        v_result,
        pg_catalog.jsonb_build_object(
            'church_id', v_church_id,
            'intake_enabled', false,
            'consent_version', NULL,
            'consent_text', NULL,
            'retention_days', NULL,
            'enabled_at', NULL,
            'updated_at', NULL
        )
    ) || pg_catalog.jsonb_build_object(
        'retention_job_last_run_at', v_retention_last_run_at,
        'retention_job_ready', v_retention_ready,
        'retention_schedule', v_schedule,
        'retention_timezone', v_timezone
    );
END;
$function$;
ALTER FUNCTION public.get_church_visitor_intake_settings() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_intake_settings()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_intake_settings()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_public_church_visitor_intake_config(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_result jsonb;
BEGIN
    IF p_church_id IS NULL THEN
        RETURN NULL;
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'church_id', c.id,
        'church_name', c.name,
        'consent_version', s.consent_version,
        'consent_text', s.consent_text
    )
      INTO v_result
      FROM public.churches c
      JOIN private.church_visitor_intake_settings s
        ON s.church_id = c.id
     WHERE c.id = p_church_id
       AND c.status = 'approved'
       AND s.intake_enabled IS TRUE
       AND EXISTS (
            SELECT 1
              FROM private.church_visitor_retention_control rc
             WHERE rc.singleton_id IS TRUE
               AND rc.last_success_at >= pg_catalog.clock_timestamp() - INTERVAL '36 hours'
       )
       AND private.church_has_subscription_entitlement(
            c.id, pg_catalog.statement_timestamp()
       );

    RETURN v_result;
END;
$function$;
ALTER FUNCTION public.get_public_church_visitor_intake_config(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_public_church_visitor_intake_config(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_public_church_visitor_intake_config(uuid)
    TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers()
RETURNS TABLE (
    profile_id uuid,
    display_name text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may view eligible visitor follow-up workers.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                    NULLIF(pg_catalog.btrim(p.full_name), ''),
                    'Church member')::text,
           p.role::text
      FROM public.profiles p
     WHERE p.church_id = v_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND p.is_verified IS TRUE
       AND p.role NOT IN ('super_admin', 'super-admin')
       AND NOT public.is_platform_admin(p.id)
     ORDER BY COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                       NULLIF(pg_catalog.btrim(p.full_name), ''),
                       'Church member'),
              p.id;
END;
$function$;
ALTER FUNCTION public.get_church_visitor_followup_workers() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_followup_workers()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_followup_workers()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_linkable_members()
RETURNS TABLE (
    profile_id uuid,
    display_name text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only the visitor-owning Church Admin may search for verified member links.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                    NULLIF(pg_catalog.btrim(p.full_name), ''),
                    'Church member')::text,
           p.role::text
      FROM public.profiles p
      JOIN auth.users u ON u.id = p.id
     WHERE p.church_id = v_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND p.is_verified IS TRUE
       AND u.email_confirmed_at IS NOT NULL
       AND p.role NOT IN ('church_admin', 'super_admin', 'super-admin')
       AND NOT public.is_platform_admin(p.id)
       AND NOT EXISTS (
            SELECT 1 FROM private.church_visitors linked
             WHERE linked.church_id = v_church_id
               AND linked.linked_profile_id = p.id
       )
     ORDER BY COALESCE(NULLIF(pg_catalog.btrim(p.display_name), ''),
                       NULLIF(pg_catalog.btrim(p.full_name), ''),
                       'Church member'),
              p.id;
END;
$function$;
ALTER FUNCTION public.get_church_visitor_linkable_members() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_linkable_members()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_linkable_members()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.create_church_visitor(
    p_display_name text,
    p_email text,
    p_phone text,
    p_preferred_contact_method text,
    p_capture_source text,
    p_consent_version text,
    p_consent_confirmed boolean,
    p_event_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_setting private.church_visitor_intake_settings%ROWTYPE;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_display_name, '')), '');
    v_email text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, ''))), '');
    v_phone text := NULLIF(pg_catalog.regexp_replace(COALESCE(p_phone, ''), '[[:space:]]+', '', 'g'), '');
    v_visitor_id uuid;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_actor IS NULL OR v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may create a staff-assisted visitor record.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.* INTO v_setting
      FROM private.church_visitor_intake_settings AS s
     WHERE s.church_id = v_church_id;

    IF NOT FOUND OR v_setting.consent_version IS NULL
       OR v_setting.consent_text IS NULL OR v_setting.retention_days IS NULL THEN
        RAISE EXCEPTION 'Configure the church visitor consent and retention settings before recording a visitor.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.church_visitor_retention_control rc
         WHERE rc.singleton_id IS TRUE
           AND rc.last_success_at >= pg_catalog.clock_timestamp() - INTERVAL '36 hours'
    ) THEN
        RAISE EXCEPTION 'Visitor contact capture is paused because the automatic retention job is not healthy.'
            USING ERRCODE = '55000';
    END IF;

    IF p_consent_confirmed IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Confirm that the visitor explicitly requested church welcome and follow-up.'
            USING ERRCODE = '42501';
    END IF;
    IF p_consent_version IS DISTINCT FROM v_setting.consent_version THEN
        RAISE EXCEPTION 'The visitor consent version is out of date.'
            USING ERRCODE = '22023';
    END IF;
    IF v_name IS NULL OR pg_catalog.length(v_name) NOT BETWEEN 2 AND 120
       OR v_name ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Enter a visitor name between 2 and 120 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_email IS NULL AND v_phone IS NULL THEN
        RAISE EXCEPTION 'A visitor must choose at least one contact method to request follow-up.'
            USING ERRCODE = '22023';
    END IF;
    IF v_email IS NOT NULL AND (
        pg_catalog.length(v_email) > 254
        OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    ) THEN
        RAISE EXCEPTION 'Enter a valid email address.'
            USING ERRCODE = '22023';
    END IF;
    IF v_phone IS NOT NULL AND (
        pg_catalog.length(v_phone) NOT BETWEEN 7 AND 25
        OR v_phone !~ '^\+?[0-9(). -]+$'
        OR v_phone !~ '[0-9]{7}'
    ) THEN
        RAISE EXCEPTION 'Enter a valid phone number.'
            USING ERRCODE = '22023';
    END IF;
    IF p_preferred_contact_method IS NULL OR p_preferred_contact_method NOT IN ('email', 'phone')
       OR (p_preferred_contact_method = 'email' AND v_email IS NULL)
       OR (p_preferred_contact_method = 'phone' AND v_phone IS NULL) THEN
        RAISE EXCEPTION 'Choose a contact method that has been provided.'
            USING ERRCODE = '22023';
    END IF;
    IF p_capture_source IS NULL OR p_capture_source NOT IN ('staff_assisted', 'event_referral') THEN
        RAISE EXCEPTION 'Choose a valid staff-assisted visitor source.'
            USING ERRCODE = '22023';
    END IF;
    IF p_capture_source = 'event_referral' AND (
        p_event_id IS NULL OR NOT EXISTS (
            SELECT 1 FROM public.events e
             WHERE e.id = p_event_id
               AND (e.church_id = v_church_id OR e.host_church_id = v_church_id)
        )
    ) THEN
        RAISE EXCEPTION 'The selected event does not belong to this church.'
            USING ERRCODE = '42501';
    END IF;
    IF p_capture_source = 'staff_assisted' AND p_event_id IS NOT NULL THEN
        RAISE EXCEPTION 'An event can only be attached to an event referral.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.church_visitors (
        church_id, display_name, email, phone, preferred_contact_method,
        consent_version, capture_source, source_event_id, created_by
    )
    VALUES (
        v_church_id, v_name, v_email, v_phone, p_preferred_contact_method,
        v_setting.consent_version, p_capture_source, p_event_id, v_actor
    )
    RETURNING id INTO v_visitor_id;

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_church_id, v_visitor_id, v_actor, 'staff_record_created',
        pg_catalog.jsonb_build_object('capture_source', p_capture_source)
    );

    RETURN v_visitor_id;
END;
$function$;
ALTER FUNCTION public.create_church_visitor(text, text, text, text, text, text, boolean, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_church_visitor(text, text, text, text, text, text, boolean, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_church_visitor(text, text, text, text, text, text, boolean, uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.submit_church_visitor_intake(
    p_church_id uuid,
    p_display_name text,
    p_email text,
    p_phone text,
    p_preferred_contact_method text,
    p_capture_source text,
    p_consent_version text,
    p_consent_given boolean,
    p_event_id uuid,
    p_ip_fingerprint text,
    p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_setting private.church_visitor_intake_settings%ROWTYPE;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_display_name, '')), '');
    v_email text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, ''))), '');
    v_phone text := NULLIF(pg_catalog.regexp_replace(COALESCE(p_phone, ''), '[[:space:]]+', '', 'g'), '');
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_window timestamptz;
    v_count integer;
    v_visitor_id uuid;
BEGIN
    IF p_consent_given IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Explicit consent is required to submit an identifiable visitor request.'
            USING ERRCODE = '42501';
    END IF;
    IF p_church_id IS NULL OR p_idempotency_key IS NULL
       OR COALESCE(p_ip_fingerprint, '') !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'The visitor request could not be validated.'
            USING ERRCODE = '22023';
    END IF;

    SELECT s.* INTO v_setting
      FROM private.church_visitor_intake_settings AS s
      JOIN public.churches AS c ON c.id = s.church_id
     WHERE s.church_id = p_church_id
       AND s.intake_enabled IS TRUE
       AND s.consent_version = p_consent_version
       AND c.status = 'approved'
       AND EXISTS (
            SELECT 1 FROM private.church_visitor_retention_control rc
             WHERE rc.singleton_id IS TRUE
               AND rc.last_success_at >= pg_catalog.clock_timestamp() - INTERVAL '36 hours'
       )
       AND private.church_has_subscription_entitlement(
            p_church_id, pg_catalog.statement_timestamp()
       );

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Visitor intake is not enabled for this church or the consent version has changed.'
            USING ERRCODE = '42501';
    END IF;

    IF v_name IS NULL OR pg_catalog.length(v_name) NOT BETWEEN 2 AND 120
       OR v_name ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Enter a visitor name between 2 and 120 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_email IS NULL AND v_phone IS NULL THEN
        RAISE EXCEPTION 'Choose a contact method to request a church welcome.'
            USING ERRCODE = '22023';
    END IF;
    IF v_email IS NOT NULL AND (
        pg_catalog.length(v_email) > 254
        OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    ) THEN
        RAISE EXCEPTION 'Enter a valid email address.'
            USING ERRCODE = '22023';
    END IF;
    IF v_phone IS NOT NULL AND (
        pg_catalog.length(v_phone) NOT BETWEEN 7 AND 25
        OR v_phone !~ '^\+?[0-9(). -]+$'
        OR v_phone !~ '[0-9]{7}'
    ) THEN
        RAISE EXCEPTION 'Enter a valid phone number.'
            USING ERRCODE = '22023';
    END IF;
    IF p_preferred_contact_method IS NULL OR p_preferred_contact_method NOT IN ('email', 'phone')
       OR (p_preferred_contact_method = 'email' AND v_email IS NULL)
       OR (p_preferred_contact_method = 'phone' AND v_phone IS NULL) THEN
        RAISE EXCEPTION 'Choose a contact method that has been provided.'
            USING ERRCODE = '22023';
    END IF;
    IF p_capture_source IS NULL OR p_capture_source NOT IN ('church_qr', 'public_church', 'event_referral') THEN
        RAISE EXCEPTION 'Choose a valid visitor intake source.'
            USING ERRCODE = '22023';
    END IF;
    IF p_capture_source = 'event_referral' AND (
        p_event_id IS NULL OR NOT EXISTS (
            SELECT 1 FROM public.events e
             WHERE e.id = p_event_id
               AND (e.church_id = p_church_id OR e.host_church_id = p_church_id)
        )
    ) THEN
        RAISE EXCEPTION 'The selected event does not belong to this church.'
            USING ERRCODE = '42501';
    END IF;
    IF p_capture_source <> 'event_referral' AND p_event_id IS NOT NULL THEN
        RAISE EXCEPTION 'An event can only be attached to an event referral.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.church_visitors v
         WHERE v.church_id = p_church_id
           AND v.intake_idempotency_key = p_idempotency_key
    ) THEN
        RETURN pg_catalog.jsonb_build_object('success', true, 'received', true);
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        7142061, pg_catalog.hashtext(p_ip_fingerprint)
    );

    DELETE FROM private.church_visitor_intake_rate_limits
     WHERE window_started_at < v_now - INTERVAL '1 day';

    SELECT r.window_started_at, r.attempt_count
      INTO v_window, v_count
      FROM private.church_visitor_intake_rate_limits r
     WHERE r.ip_fingerprint = p_ip_fingerprint
     FOR UPDATE;

    IF NOT FOUND OR v_now - v_window >= INTERVAL '15 minutes' THEN
        INSERT INTO private.church_visitor_intake_rate_limits (
            ip_fingerprint, window_started_at, attempt_count, updated_at
        )
        VALUES (p_ip_fingerprint, v_now, 1, v_now)
        ON CONFLICT (ip_fingerprint) DO UPDATE
           SET window_started_at = EXCLUDED.window_started_at,
               attempt_count = 1,
               updated_at = EXCLUDED.updated_at;
    ELSE
        IF v_count >= 8 THEN
            RAISE EXCEPTION 'Too many visitor requests. Please try again later.'
                USING ERRCODE = '55000';
        END IF;
        UPDATE private.church_visitor_intake_rate_limits
           SET attempt_count = attempt_count + 1,
               updated_at = v_now
         WHERE ip_fingerprint = p_ip_fingerprint;
    END IF;

    INSERT INTO private.church_visitors (
        church_id, display_name, email, phone, preferred_contact_method,
        consent_version, capture_source, source_event_id, intake_idempotency_key
    )
    VALUES (
        p_church_id, v_name, v_email, v_phone, p_preferred_contact_method,
        v_setting.consent_version, p_capture_source, p_event_id, p_idempotency_key
    )
    ON CONFLICT (church_id, intake_idempotency_key)
        WHERE intake_idempotency_key IS NOT NULL
    DO NOTHING
    RETURNING id INTO v_visitor_id;

    IF v_visitor_id IS NULL THEN
        RETURN pg_catalog.jsonb_build_object('success', true, 'received', true);
    END IF;

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, action, metadata
    )
    VALUES (
        p_church_id, v_visitor_id, 'intake_submitted',
        pg_catalog.jsonb_build_object(
            'capture_source', p_capture_source,
            'preferred_contact_method', p_preferred_contact_method
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true, 'received', true);
END;
$function$;
ALTER FUNCTION public.submit_church_visitor_intake(uuid, text, text, text, text, text, text, boolean, uuid, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_church_visitor_intake(uuid, text, text, text, text, text, text, boolean, uuid, text, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.submit_church_visitor_intake(uuid, text, text, text, text, text, text, boolean, uuid, text, uuid)
    TO service_role;

CREATE OR REPLACE FUNCTION public.get_church_visitors(
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS TABLE (
    visitor_id uuid,
    display_name text,
    email text,
    phone text,
    preferred_contact_method text,
    capture_source text,
    created_at timestamptz,
    visit_count bigint,
    last_visit_at timestamptz,
    assignment_id uuid,
    assigned_profile_id uuid,
    assignment_status text,
    next_follow_up_at timestamptz,
    linked_profile_id uuid,
    linked_profile_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT p.church_id INTO v_church_id
      FROM public.profiles p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may view the church visitor register.'
            USING ERRCODE = '42501';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Choose a page size between 1 and 100 and a non-negative offset.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT v.id, v.display_name, v.email, v.phone, v.preferred_contact_method,
           v.capture_source, v.created_at,
           COALESCE(vis.visit_count, 0)::bigint, vis.last_visit_at,
           a.id, a.assigned_profile_id, a.status, a.due_at, v.linked_profile_id,
           CASE WHEN v.linked_profile_id IS NULL THEN NULL ELSE
                COALESCE(NULLIF(pg_catalog.btrim(lp.display_name), ''),
                         NULLIF(pg_catalog.btrim(lp.full_name), ''), 'Verified member') END::text
      FROM private.church_visitors v
      LEFT JOIN public.profiles lp ON lp.id = v.linked_profile_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.count(*) AS visit_count,
                 pg_catalog.max(x.visited_at) AS last_visit_at
            FROM private.church_visitor_visits x
           WHERE x.visitor_id = v.id
      ) vis ON true
      LEFT JOIN LATERAL (
          SELECT x.id, x.assigned_profile_id, x.status, x.due_at
            FROM private.church_visitor_assignments x
           WHERE x.visitor_id = v.id
           ORDER BY CASE WHEN x.status = 'active' THEN 0 ELSE 1 END,
                    x.assigned_at DESC
           LIMIT 1
      ) a ON true
     WHERE v.church_id = v_church_id
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
     ORDER BY v.created_at DESC, v.id
     LIMIT p_limit OFFSET p_offset;
END;
$function$;
ALTER FUNCTION public.get_church_visitors(integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitors(integer, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitors(integer, integer)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_assigned_church_visitors(
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS TABLE (
    visitor_id uuid,
    display_name text,
    email text,
    phone text,
    preferred_contact_method text,
    capture_source text,
    created_at timestamptz,
    visit_count bigint,
    last_visit_at timestamptz,
    assignment_id uuid,
    assignment_status text,
    next_follow_up_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'An active signed-in church member is required.'
            USING ERRCODE = '42501';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Choose a page size between 1 and 100 and a non-negative offset.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT v.id, v.display_name, v.email, v.phone, v.preferred_contact_method,
           v.capture_source, v.created_at,
           COALESCE(vis.visit_count, 0)::bigint, vis.last_visit_at,
           a.id, a.status, a.due_at
      FROM private.church_visitor_assignments a
      JOIN private.church_visitors v
        ON v.church_id = a.church_id AND v.id = a.visitor_id
      JOIN public.profiles p
        ON p.id = a.assigned_profile_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.count(*) AS visit_count,
                 pg_catalog.max(x.visited_at) AS last_visit_at
            FROM private.church_visitor_visits x
           WHERE x.visitor_id = v.id
      ) vis ON true
     WHERE a.assigned_profile_id = auth.uid()
       AND a.status = 'active'
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
       AND private.can_access_assigned_church_visitor(v.id)
     ORDER BY a.due_at NULLS LAST, a.assigned_at DESC
     LIMIT p_limit OFFSET p_offset;
END;
$function$;
ALTER FUNCTION public.get_my_assigned_church_visitors(integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_assigned_church_visitors(integer, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_assigned_church_visitors(integer, integer)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.assign_church_visitor(
    p_visitor_id uuid,
    p_assigned_profile_id uuid,
    p_due_at timestamptz
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_assignment_id uuid;
    v_previous_profile uuid;
BEGIN
    SELECT v.church_id INTO v_church_id
      FROM private.church_visitors v
     WHERE v.id = p_visitor_id
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only the visitor-owning Church Admin may assign follow-up.'
            USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id = p_assigned_profile_id
           AND p.church_id = v_church_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND p.is_verified IS TRUE
           AND p.role NOT IN ('super_admin', 'super-admin')
           AND NOT public.is_platform_admin(p.id)
    ) THEN
        RAISE EXCEPTION 'The follow-up worker must be an active, verified, unblocked member of this church.'
            USING ERRCODE = '42501';
    END IF;
    IF p_due_at IS NOT NULL AND (
        p_due_at <= pg_catalog.clock_timestamp()
        OR p_due_at > pg_catalog.clock_timestamp() + INTERVAL '365 days'
    ) THEN
        RAISE EXCEPTION 'The follow-up date must be in the future and within 365 days.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.assigned_profile_id INTO v_previous_profile
      FROM private.church_visitor_assignments a
     WHERE a.visitor_id = p_visitor_id
       AND a.status = 'active'
     FOR UPDATE;

    IF FOUND THEN
        UPDATE private.church_visitor_assignments
           SET status = 'revoked',
               revoked_at = pg_catalog.clock_timestamp(),
               revoked_by = v_actor,
               updated_at = pg_catalog.clock_timestamp()
         WHERE visitor_id = p_visitor_id
           AND status = 'active';

        INSERT INTO private.church_visitor_followup_log (
            church_id, visitor_id, actor_profile_id,
            action_type, operational_note
        )
        VALUES (v_church_id, p_visitor_id, v_actor, 'reassigned', NULL);
    END IF;

    INSERT INTO private.church_visitor_assignments (
        church_id, visitor_id, assigned_profile_id, assigned_by, due_at
    )
    VALUES (v_church_id, p_visitor_id, p_assigned_profile_id, v_actor, p_due_at)
    RETURNING id INTO v_assignment_id;

    INSERT INTO private.church_visitor_followup_log (
        church_id, visitor_id, assignment_id, actor_profile_id,
        action_type
    )
    VALUES (v_church_id, p_visitor_id, v_assignment_id, v_actor,
            CASE WHEN v_previous_profile IS NULL THEN 'assigned' ELSE 'reassigned' END);

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_church_id, p_visitor_id, v_actor, 'assignment_created',
        pg_catalog.jsonb_build_object(
            'assigned_profile_id', p_assigned_profile_id,
            'replaced_profile_id', v_previous_profile
        )
    );

    RETURN v_assignment_id;
END;
$function$;
ALTER FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.record_my_church_visitor_followup(
    p_assignment_id uuid,
    p_action text,
    p_next_follow_up_at timestamptz DEFAULT NULL,
    p_contact_method text DEFAULT NULL,
    p_outcome text DEFAULT NULL,
    p_operational_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_assignment private.church_visitor_assignments%ROWTYPE;
    v_note text := NULLIF(pg_catalog.btrim(COALESCE(p_operational_note, '')), '');
    v_outcome text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_outcome, ''))), '');
    v_contact text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_contact_method, ''))), '');
    v_new_status text;
    v_next timestamptz;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT a.* INTO v_assignment
      FROM private.church_visitor_assignments a
      JOIN private.church_visitors v
        ON v.id = a.visitor_id AND v.church_id = a.church_id
     WHERE a.id = p_assignment_id
       AND a.status = 'active'
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
       AND (
            a.assigned_profile_id = v_actor
            OR private.can_manage_church_visitors(a.church_id)
       )
     FOR UPDATE OF a;

    IF NOT FOUND
       OR (
            v_assignment.assigned_profile_id <> v_actor
            AND NOT private.can_manage_church_visitors(v_assignment.church_id)
       ) THEN
        RAISE EXCEPTION 'This visitor follow-up is not assigned to your account.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.can_access_assigned_church_visitor(v_assignment.visitor_id)
       AND NOT private.can_manage_church_visitors(v_assignment.church_id) THEN
        RAISE EXCEPTION 'You are no longer authorized to access this visitor.'
            USING ERRCODE = '42501';
    END IF;

    IF p_action IS NULL OR p_action NOT IN (
        'follow_up_scheduled', 'contact_attempted', 'contacted',
        'meeting_scheduled', 'completed', 'declined'
    ) THEN
        RAISE EXCEPTION 'Choose a valid visitor follow-up action.'
            USING ERRCODE = '22023';
    END IF;
    IF v_note IS NOT NULL AND pg_catalog.length(v_note) > 500 THEN
        RAISE EXCEPTION 'Operational notes may not exceed 500 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF p_next_follow_up_at IS NOT NULL AND (
        p_next_follow_up_at <= pg_catalog.clock_timestamp()
        OR p_next_follow_up_at > pg_catalog.clock_timestamp() + INTERVAL '365 days'
    ) THEN
        RAISE EXCEPTION 'The next follow-up date must be in the future and within 365 days.'
            USING ERRCODE = '22023';
    END IF;
    IF p_action = 'follow_up_scheduled' AND p_next_follow_up_at IS NULL THEN
        RAISE EXCEPTION 'Choose a future date for the follow-up.'
            USING ERRCODE = '22023';
    END IF;
    IF p_action IN ('contact_attempted', 'contacted', 'meeting_scheduled')
       AND (v_contact IS NULL OR v_contact NOT IN ('phone', 'email', 'in_person', 'message', 'other')) THEN
        RAISE EXCEPTION 'Choose the contact method used.'
            USING ERRCODE = '22023';
    END IF;
    IF p_action = 'contact_attempted'
       AND (v_outcome IS NULL OR v_outcome NOT IN ('attempted_no_answer', 'invalid_contact', 'follow_up_required')) THEN
        RAISE EXCEPTION 'Choose an outcome for this contact attempt.'
            USING ERRCODE = '22023';
    END IF;
    IF p_action = 'contacted'
       AND (v_outcome IS NULL OR v_outcome NOT IN ('contacted', 'follow_up_required', 'not_interested')) THEN
        RAISE EXCEPTION 'Choose an outcome for the successful contact.'
            USING ERRCODE = '22023';
    END IF;
    IF p_action = 'meeting_scheduled'
       AND (v_outcome IS DISTINCT FROM 'meeting_scheduled' OR p_next_follow_up_at IS NULL) THEN
        RAISE EXCEPTION 'A meeting requires a meeting outcome and a future date.'
            USING ERRCODE = '22023';
    END IF;

    IF p_action = 'completed' THEN
        v_new_status := 'completed';
    ELSIF p_action = 'declined'
       OR (p_action = 'contacted' AND v_outcome = 'not_interested') THEN
        v_new_status := 'declined';
    ELSE
        v_new_status := 'active';
    END IF;
    v_next := CASE
        WHEN v_new_status IN ('completed', 'declined') THEN NULL
        WHEN p_next_follow_up_at IS NOT NULL THEN p_next_follow_up_at
        ELSE v_assignment.due_at
    END;

    UPDATE private.church_visitor_assignments
       SET status = v_new_status,
           due_at = v_next,
           completed_at = CASE WHEN v_new_status IN ('completed','declined')
                               THEN pg_catalog.clock_timestamp() ELSE NULL END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_assignment.id;

    INSERT INTO private.church_visitor_followup_log (
        church_id, visitor_id, assignment_id, actor_profile_id,
        action_type, contact_method, outcome, next_follow_up_at, operational_note
    )
    VALUES (
        v_assignment.church_id, v_assignment.visitor_id, v_assignment.id, v_actor,
        p_action, v_contact, v_outcome, v_next, v_note
    );

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_assignment.church_id, v_assignment.visitor_id, v_actor, 'followup_recorded',
        pg_catalog.jsonb_build_object('action', p_action, 'outcome', v_outcome)
    );

    RETURN pg_catalog.jsonb_build_object(
        'assignment_id', v_assignment.id,
        'status', v_new_status,
        'next_follow_up_at', v_next,
        'outcome', v_outcome
    );
END;
$function$;
ALTER FUNCTION public.record_my_church_visitor_followup(uuid, text, timestamptz, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_my_church_visitor_followup(uuid, text, timestamptz, text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_my_church_visitor_followup(uuid, text, timestamptz, text, text, text)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.record_church_visitor_visit(
    p_visitor_id uuid,
    p_visit_type text,
    p_attendance_session_id uuid DEFAULT NULL,
    p_source_event_id uuid DEFAULT NULL,
    p_visited_at timestamptz DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_visited_at timestamptz := COALESCE(p_visited_at, pg_catalog.clock_timestamp());
    v_visit_id uuid;
BEGIN
    SELECT v.church_id INTO v_church_id
      FROM private.church_visitors v
     WHERE v.id = p_visitor_id
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL;

    IF v_church_id IS NULL OR (
        NOT private.can_manage_church_visitors(v_church_id)
        AND NOT private.can_access_assigned_church_visitor(p_visitor_id)
    ) THEN
        RAISE EXCEPTION 'You are not authorized to record a visit for this visitor.'
            USING ERRCODE = '42501';
    END IF;
    IF v_visited_at > pg_catalog.clock_timestamp() + INTERVAL '5 minutes' THEN
        RAISE EXCEPTION 'A visit cannot be recorded in the future.'
            USING ERRCODE = '22023';
    END IF;

    IF p_visit_type = 'service' THEN
        IF p_attendance_session_id IS NULL OR p_source_event_id IS NOT NULL
           OR NOT EXISTS (
                SELECT 1 FROM private.church_attendance_sessions s
                 WHERE s.id = p_attendance_session_id
                   AND s.church_id = v_church_id
                   AND s.session_type = 'church_service'
                   AND s.group_id IS NULL
                   AND s.status <> 'cancelled'
           ) THEN
            RAISE EXCEPTION 'Select a valid service session belonging to this church.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF p_visit_type = 'event' THEN
        IF p_source_event_id IS NULL OR p_attendance_session_id IS NOT NULL
           OR NOT EXISTS (
                SELECT 1 FROM public.events e
                 WHERE e.id = p_source_event_id
                   AND (e.church_id = v_church_id OR e.host_church_id = v_church_id)
           ) THEN
            RAISE EXCEPTION 'Select an event belonging to this church.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF p_visit_type = 'other' THEN
        IF p_attendance_session_id IS NOT NULL OR p_source_event_id IS NOT NULL THEN
            RAISE EXCEPTION 'A general church visit cannot reference a service or event.'
                USING ERRCODE = '22023';
        END IF;
    ELSE
        RAISE EXCEPTION 'Choose a valid visit type.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.church_visitor_visits (
        church_id, visitor_id, attendance_session_id,
        source_event_id, visit_type, visited_at, recorded_by
    )
    VALUES (
        v_church_id, p_visitor_id, p_attendance_session_id,
        p_source_event_id, p_visit_type, v_visited_at, v_actor
    )
    ON CONFLICT DO NOTHING
    RETURNING id INTO v_visit_id;

    IF v_visit_id IS NULL THEN
        SELECT x.id INTO v_visit_id
          FROM private.church_visitor_visits x
         WHERE x.visitor_id = p_visitor_id
           AND (
                (p_attendance_session_id IS NOT NULL
                 AND x.attendance_session_id = p_attendance_session_id)
                OR
                (p_source_event_id IS NOT NULL
                 AND x.source_event_id = p_source_event_id)
           )
         ORDER BY x.created_at
         LIMIT 1;
        RETURN v_visit_id;
    END IF;

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_church_id, p_visitor_id, v_actor, 'visit_recorded',
        pg_catalog.jsonb_build_object('visit_type', p_visit_type)
    );

    RETURN v_visit_id;
END;
$function$;
ALTER FUNCTION public.record_church_visitor_visit(uuid, text, uuid, uuid, timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_church_visitor_visit(uuid, text, uuid, uuid, timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_church_visitor_visit(uuid, text, uuid, uuid, timestamptz)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.link_church_visitor_to_member(
    p_visitor_id uuid,
    p_profile_id uuid,
    p_reason text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_existing_link_profile_id uuid;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    SELECT v.church_id, v.linked_profile_id
      INTO v_church_id, v_existing_link_profile_id
      FROM private.church_visitors v
     WHERE v.id = p_visitor_id
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only the visitor-owning Church Admin may link a visitor to a member.'
            USING ERRCODE = '42501';
    END IF;
    IF v_reason IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 250 THEN
        RAISE EXCEPTION 'Record a short reason confirming how the person''s identity was verified.'
            USING ERRCODE = '22023';
    END IF;
    IF v_existing_link_profile_id IS NOT NULL THEN
        IF v_existing_link_profile_id = p_profile_id THEN
            RETURN true;
        END IF;
        RAISE EXCEPTION 'This visitor is already linked to a different member. A separate audited correction workflow is required; the original link cannot be overwritten.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles p
          JOIN auth.users u ON u.id = p.id
         WHERE p.id = p_profile_id
           AND p.church_id = v_church_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND p.is_verified IS TRUE
           AND u.email_confirmed_at IS NOT NULL
           AND p.role NOT IN ('church_admin', 'super_admin', 'super-admin')
           AND NOT public.is_platform_admin(p.id)
    ) THEN
        RAISE EXCEPTION 'The member must be active, verified, email-confirmed, belong to this church and not be a platform administrator or Church Admin account.'
            USING ERRCODE = '42501';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.church_visitors other
         WHERE other.church_id = v_church_id
           AND other.linked_profile_id = p_profile_id
           AND other.id <> p_visitor_id
    ) THEN
        RAISE EXCEPTION 'This member is already linked to another visitor record. Review possible duplicates before proceeding.'
            USING ERRCODE = '23505';
    END IF;

    UPDATE private.church_visitors
       SET linked_profile_id = p_profile_id,
           linked_at = pg_catalog.clock_timestamp(),
           linked_by = v_actor,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_visitor_id;

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, reason, metadata
    )
    VALUES (
        v_church_id, p_visitor_id, v_actor, 'member_linked', v_reason,
        pg_catalog.jsonb_build_object('profile_id', p_profile_id)
    );

    RETURN true;
END;
$function$;
ALTER FUNCTION public.link_church_visitor_to_member(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.link_church_visitor_to_member(uuid, uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.link_church_visitor_to_member(uuid, uuid, text)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.withdraw_church_visitor_consent(
    p_visitor_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_linked_profile_id uuid;
BEGIN
    SELECT v.church_id, v.linked_profile_id
      INTO v_church_id, v_linked_profile_id
      FROM private.church_visitors v
     WHERE v.id = p_visitor_id
       AND v.consent_withdrawn_at IS NULL
       AND v.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL OR (
        NOT private.can_manage_church_visitors(v_church_id)
        AND NOT private.can_access_assigned_church_visitor(p_visitor_id)
    ) THEN
        RAISE EXCEPTION 'You are not authorized to process this visitor consent withdrawal.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.church_visitors
       SET display_name = CASE
               WHEN v_linked_profile_id IS NULL THEN 'Former visitor'
               ELSE display_name
           END,
           email = NULL,
           phone = NULL,
           preferred_contact_method = NULL,
           consent_withdrawn_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_visitor_id;

    UPDATE private.church_visitor_assignments
       SET status = 'revoked',
           revoked_at = pg_catalog.clock_timestamp(),
           revoked_by = v_actor,
           updated_at = pg_catalog.clock_timestamp()
     WHERE visitor_id = p_visitor_id
       AND status = 'active';

    -- Withdrawal ends the agreed follow-up purpose immediately. Keep the
    -- activity metadata for audit, but remove free-text notes that may contain
    -- visitor contact details or other personal information.
    UPDATE private.church_visitor_followup_log
       SET operational_note = NULL
     WHERE visitor_id = p_visitor_id
       AND operational_note IS NOT NULL;

    INSERT INTO private.church_visitor_followup_log (
        church_id, visitor_id, actor_profile_id, action_type
    )
    VALUES (v_church_id, p_visitor_id, v_actor, 'consent_withdrawn');

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action
    )
    VALUES (v_church_id, p_visitor_id, v_actor, 'consent_withdrawn');

    RETURN true;
END;
$function$;
ALTER FUNCTION public.withdraw_church_visitor_consent(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.withdraw_church_visitor_consent(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.withdraw_church_visitor_consent(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.anonymize_expired_church_visitors()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_row record;
    v_count integer := 0;
    v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
    FOR v_row IN
        SELECT v.id, v.church_id, v.linked_profile_id
          FROM private.church_visitors v
          JOIN private.church_visitor_intake_settings s
            ON s.church_id = v.church_id
         WHERE v.retention_anonymized_at IS NULL
           AND v.consent_withdrawn_at IS NULL
           AND COALESCE(
                (SELECT pg_catalog.max(x.visited_at)
                   FROM private.church_visitor_visits x
                  WHERE x.visitor_id = v.id),
                v.consent_given_at
           ) <= v_now - (s.retention_days * INTERVAL '1 day')
         FOR UPDATE OF v
    LOOP
        UPDATE private.church_visitors
           SET display_name = CASE
                   WHEN v_row.linked_profile_id IS NULL THEN 'Former visitor'
                   ELSE display_name
               END,
               email = NULL,
               phone = NULL,
               preferred_contact_method = NULL,
               retention_anonymized_at = v_now,
               updated_at = v_now
         WHERE id = v_row.id;

        UPDATE private.church_visitor_assignments
           SET status = 'revoked',
               revoked_at = v_now,
               updated_at = v_now
         WHERE visitor_id = v_row.id
           AND status = 'active';

        UPDATE private.church_visitor_followup_log
           SET operational_note = NULL
         WHERE visitor_id = v_row.id;

        INSERT INTO private.church_visitor_followup_log (
            church_id, visitor_id, action_type, created_at
        )
        VALUES (v_row.church_id, v_row.id, 'retention_anonymized', v_now);

        INSERT INTO private.church_visitor_audit_log (
            church_id, visitor_id, action, created_at
        )
        VALUES (v_row.church_id, v_row.id, 'retention_anonymized', v_now);

        v_count := v_count + 1;
    END LOOP;

    RETURN v_count;
END;
$function$;
ALTER FUNCTION public.anonymize_expired_church_visitors() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.anonymize_expired_church_visitors()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.anonymize_expired_church_visitors()
    TO service_role;

CREATE OR REPLACE FUNCTION public.run_church_visitor_retention()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_anonymized integer;
    v_now timestamptz;
BEGIN
    v_anonymized := public.anonymize_expired_church_visitors();
    v_now := pg_catalog.clock_timestamp();

    UPDATE private.church_visitor_retention_control
       SET last_success_at = v_now,
           last_anonymized_count = v_anonymized,
           updated_at = v_now
     WHERE singleton_id IS TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Visitor retention control row is missing.'
            USING ERRCODE = '55000';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'last_success_at', v_now,
        'anonymized_count', v_anonymized
    );
END;
$function$;
ALTER FUNCTION public.run_church_visitor_retention() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.run_church_visitor_retention()
    FROM PUBLIC, anon, authenticated, service_role;

-- Run once during migration so initial enablement can proceed after the first
-- successful retention sweep. pg_cron then repeats at 23:15 GMT (02:15 Kampala).
DO $schedule$
DECLARE
    v_job_id bigint;
BEGIN
    -- cron.unschedule(job_name) raises when the named job does not exist.
    -- Only remove an existing job owned by the migration user; this also keeps
    -- the migration safe on a fresh project where no prior job is registered.
    IF EXISTS (
        SELECT 1
          FROM cron.job
         WHERE jobname = 'believersmeet-church-visitor-retention'
           AND username = CURRENT_USER::name
    ) THEN
        PERFORM cron.unschedule('believersmeet-church-visitor-retention');
    END IF;

    v_job_id := cron.schedule(
        'believersmeet-church-visitor-retention',
        '15 23 * * *',
        'SELECT public.run_church_visitor_retention();'
    );
    IF v_job_id IS NULL THEN
        RAISE EXCEPTION 'Could not register the BelieversMeet visitor retention schedule.'
            USING ERRCODE = '55000';
    END IF;
END;
$schedule$;

SELECT public.run_church_visitor_retention();

NOTIFY pgrst, 'reload schema';

-- Source: supabase/migrations/20261217083000_add_church_attendance_reporting_rpc.sql
-- P1-G: aggregate-only church attendance reporting.
-- Candidate source only. This migration is not applied to shared Staging or Production.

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

-- Source: supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql
-- P1-G: church-scoped and assignee-scoped aggregate visitor reporting.
-- Candidate source only. This migration is not applied to shared Staging or Production.
-- Aggregate RPCs intentionally return no visitor names, IDs, contact details or operational notes.

CREATE OR REPLACE FUNCTION public.get_church_visitor_report(
    p_from timestamptz,
    p_to timestamptz
)
RETURNS TABLE (
    consented_profiles_created bigint,
    identified_visits bigint,
    service_visits bigint,
    event_visits bigint,
    other_visits bigint,
    returning_visitors bigint,
    active_assignments bigint,
    overdue_active_assignments bigint,
    completed_assignments bigint,
    declined_assignments bigint,
    follow_up_actions bigint,
    contact_attempts bigint,
    contacted_actions bigint,
    meetings_scheduled bigint,
    member_links bigint,
    consent_withdrawals bigint,
    retention_anonymizations bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_as_of timestamptz := pg_catalog.statement_timestamp();
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF auth.uid() IS NULL OR v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may view church visitor reports.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days' THEN
        RAISE EXCEPTION 'Choose an ordered visitor reporting window of no more than 180 days.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = v_church_id
               AND v.created_at >= p_from AND v.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = v_church_id
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = v_church_id
               AND x.visit_type = 'service'
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = v_church_id
               AND x.visit_type = 'event'
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = v_church_id
               AND x.visit_type = 'other'
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = v_church_id
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
               AND EXISTS (
                    SELECT 1 FROM private.church_visitor_visits recent
                     WHERE recent.church_id = v.church_id
                       AND recent.visitor_id = v.id
                       AND recent.visited_at >= p_from
                       AND recent.visited_at < p_to
               )
               AND EXISTS (
                    SELECT 1 FROM private.church_visitor_visits previous
                     WHERE previous.church_id = v.church_id
                       AND previous.visitor_id = v.id
                       AND previous.visited_at < p_from
               )
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
              JOIN private.church_visitors v
                ON v.id = a.visitor_id AND v.church_id = a.church_id
             WHERE a.church_id = v_church_id
               AND a.status = 'active'
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
              JOIN private.church_visitors v
                ON v.id = a.visitor_id AND v.church_id = a.church_id
             WHERE a.church_id = v_church_id
               AND a.status = 'active'
               AND a.due_at IS NOT NULL
               AND a.due_at < v_as_of
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.status = 'completed'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.status = 'declined'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.created_at >= p_from AND l.created_at < p_to
               AND l.action_type NOT IN ('consent_withdrawn', 'retention_anonymized')
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.action_type = 'contact_attempted'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.action_type = 'contacted'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.action_type = 'meeting_scheduled'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = v_church_id
               AND v.linked_profile_id IS NOT NULL
               AND v.linked_at >= p_from AND v.linked_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = v_church_id
               AND v.consent_withdrawn_at >= p_from
               AND v.consent_withdrawn_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = v_church_id
               AND v.retention_anonymized_at >= p_from
               AND v.retention_anonymized_at < p_to
        );
END;
$function$;

ALTER FUNCTION public.get_church_visitor_report(timestamptz, timestamptz)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_church_visitor_report(timestamptz, timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_report(timestamptz, timestamptz)
    TO authenticated;

COMMENT ON FUNCTION public.get_church_visitor_report(timestamptz, timestamptz) IS
    'Returns non-identifying visitor and follow-up aggregates for the signed-in Church Admin own church only.';

-- A worker may read an aggregate of their own history only when they are
-- currently eligible in this church and have a non-revoked assignment.
-- Church Admins may inspect their own workload summary (which can be zero).
CREATE OR REPLACE FUNCTION private.can_view_my_visitor_followup_report(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles p
              JOIN public.churches c
                ON c.id = p.church_id
             WHERE p.id = auth.uid()
               AND p.church_id = p_church_id
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) IS FALSE
               AND p.role NOT IN ('super_admin', 'super-admin')
               AND NOT public.is_platform_admin(p.id)
               AND c.status = 'approved'
               AND private.church_has_subscription_entitlement(
                    p_church_id, pg_catalog.statement_timestamp()
               )
               AND (
                    p.role = 'church_admin'
                    OR (
                        p.is_verified IS TRUE
                        AND EXISTS (
                            SELECT 1
                              FROM private.church_visitor_assignments a
                             WHERE a.church_id = p_church_id
                               AND a.assigned_profile_id = p.id
                               AND a.status IN ('active', 'completed', 'declined')
                        )
                    )
               )
       );
$function$;
ALTER FUNCTION private.can_view_my_visitor_followup_report(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_view_my_visitor_followup_report(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_visitor_followup_report(
    p_from timestamptz,
    p_to timestamptz
)
RETURNS TABLE (
    active_assignments bigint,
    overdue_active_assignments bigint,
    due_in_next_seven_days bigint,
    completed_assignments bigint,
    declined_assignments bigint,
    follow_up_actions bigint,
    contact_attempts bigint,
    contacted_actions bigint,
    meetings_scheduled bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_as_of timestamptz := pg_catalog.statement_timestamp();
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles p
     WHERE p.id = v_actor
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND NOT public.is_platform_admin(p.id);

    IF v_actor IS NULL OR v_church_id IS NULL
       OR NOT private.can_view_my_visitor_followup_report(v_church_id) THEN
        RAISE EXCEPTION 'An active Church Admin or a member with an eligible visitor assignment is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days' THEN
        RAISE EXCEPTION 'Choose an ordered follow-up reporting window of no more than 180 days.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.assigned_profile_id = v_actor
               AND a.status = 'active'
               AND private.can_access_assigned_church_visitor(a.visitor_id)
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.assigned_profile_id = v_actor
               AND a.status = 'active'
               AND a.due_at IS NOT NULL
               AND a.due_at < v_as_of
               AND private.can_access_assigned_church_visitor(a.visitor_id)
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.assigned_profile_id = v_actor
               AND a.status = 'active'
               AND a.due_at >= v_as_of
               AND a.due_at < v_as_of + INTERVAL '7 days'
               AND private.can_access_assigned_church_visitor(a.visitor_id)
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.assigned_profile_id = v_actor
               AND a.status = 'completed'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = v_church_id
               AND a.assigned_profile_id = v_actor
               AND a.status = 'declined'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.actor_profile_id = v_actor
               AND l.created_at >= p_from AND l.created_at < p_to
               AND l.action_type NOT IN ('consent_withdrawn', 'retention_anonymized')
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.actor_profile_id = v_actor
               AND l.action_type = 'contact_attempted'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.actor_profile_id = v_actor
               AND l.action_type = 'contacted'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = v_church_id
               AND l.actor_profile_id = v_actor
               AND l.action_type = 'meeting_scheduled'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        );
END;
$function$;

ALTER FUNCTION public.get_my_visitor_followup_report(timestamptz, timestamptz)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_my_visitor_followup_report(timestamptz, timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_visitor_followup_report(timestamptz, timestamptz)
    TO authenticated;

COMMENT ON FUNCTION public.get_my_visitor_followup_report(timestamptz, timestamptz) IS
    'Returns aggregate-only active assignment and follow-up counts for the signed-in active worker, excluding other workers and visitor contact fields.';

NOTIFY pgrst, 'reload schema';

-- Source: supabase/migrations/20261217083200_add_attendance_report_export_audit.sql
-- P1-G: audit aggregate attendance-report CSV exports without recording report contents or PII.
-- Candidate source only. Not applied to shared Staging or Production.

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

-- Source: supabase/migrations/20261217083300_add_visitor_report_export_audit.sql
-- P1-G: audit aggregate visitor/follow-up CSV exports without storing PII or report contents.
-- Candidate source only. Not applied to shared Staging or Production.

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
        IF NOT private.can_view_my_visitor_followup_report(v_church_id) THEN
            RAISE EXCEPTION 'Only an eligible Church Admin or assigned follow-up worker may export this report.'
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

NOTIFY pgrst, 'reload schema';

-- Source: supabase/migrations/20261217100000_reject_cancelled_attendance_mutations.sql
-- Prevent manual attendance or visitor-count changes after a session is cancelled.
-- Forward-only candidate migration for PR #47. Do not apply to shared Staging or Production
-- until the parent integration and release gates have been approved.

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

NOTIFY pgrst, 'reload schema';

COMMIT;
