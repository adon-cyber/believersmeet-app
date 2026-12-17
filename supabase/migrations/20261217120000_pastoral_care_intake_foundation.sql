-- P2.1: isolated adult non-clinical pastoral-care intake foundation.
-- This workflow is separate from Prayer Wall, Counselling and general leadership
-- assignments. It deliberately stores no free-text narrative or contact details.
-- Intake is disabled until a church administrator configures consent and retention.

BEGIN;

CREATE TABLE IF NOT EXISTS public.pastoral_care_intake_policies (
    church_id uuid PRIMARY KEY REFERENCES public.churches(id) ON DELETE CASCADE,
    is_enabled boolean NOT NULL DEFAULT false,
    consent_version text,
    consent_text text,
    retention_days integer,
    updated_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT pastoral_care_policy_enabled_fields_check CHECK (
        is_enabled IS FALSE
        OR (
            consent_version IS NOT NULL
            AND pg_catalog.length(pg_catalog.btrim(consent_version)) BETWEEN 1 AND 64
            AND consent_text IS NOT NULL
            AND pg_catalog.length(pg_catalog.btrim(consent_text)) BETWEEN 60 AND 2000
            AND retention_days IS NOT NULL
            AND retention_days BETWEEN 30 AND 3650
        )
    )
);

CREATE TABLE IF NOT EXISTS public.pastoral_care_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    requester_profile_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    category text NOT NULL CHECK (category IN (
        'home_visit',
        'bereavement_support',
        'practical_support',
        'pastoral_follow_up'
    )),
    status text NOT NULL DEFAULT 'submitted' CHECK (status IN (
        'submitted', 'assigned', 'contacted', 'closed', 'withdrawn'
    )),
    consent_version text NOT NULL,
    consent_text_snapshot text NOT NULL,
    retention_days_snapshot integer NOT NULL CHECK (retention_days_snapshot BETWEEN 30 AND 3650),
    consented_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    retention_expires_at timestamptz
);

CREATE TABLE IF NOT EXISTS public.pastoral_care_routes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    pastor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    is_active boolean NOT NULL DEFAULT true,
    created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (church_id, pastor_profile_id)
);

CREATE TABLE IF NOT EXISTS public.pastoral_care_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_id uuid NOT NULL REFERENCES public.pastoral_care_requests(id) ON DELETE CASCADE,
    recipient_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    assignment_status text NOT NULL DEFAULT 'assigned'
        CHECK (assignment_status IN ('assigned', 'contacted', 'closed')),
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (church_id, request_id, recipient_profile_id)
);

CREATE TABLE IF NOT EXISTS public.pastoral_care_route_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    recipient_profile_id uuid NOT NULL,
    action text NOT NULL CHECK (action IN ('assigned', 'removed')),
    actor_id uuid,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

-- Event records contain identifiers and workflow actions only. They never contain
-- a request narrative, contact detail, medical information or child information.
CREATE TABLE IF NOT EXISTS public.pastoral_care_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_id uuid NOT NULL,
    assignment_id uuid,
    actor_id uuid,
    event_type text NOT NULL CHECK (event_type IN (
        'submitted', 'assigned', 'contacted', 'closed',
        'withdrawn', 'route_assigned', 'route_removed', 'purged'
    )),
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

-- Singleton readiness state. Only a trusted service-role process can attest
-- that a scheduled purge exists and record its successful heartbeat.
CREATE TABLE IF NOT EXISTS public.pastoral_care_retention_scheduler_state (
    id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    is_configured boolean NOT NULL DEFAULT false,
    last_successful_run_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

INSERT INTO public.pastoral_care_retention_scheduler_state (
    id, is_configured, last_successful_run_at
)
VALUES (1, false, NULL)
ON CONFLICT (id) DO NOTHING;

CREATE INDEX IF NOT EXISTS pastoral_care_requests_requester_idx
    ON public.pastoral_care_requests (requester_profile_id, submitted_at DESC);
CREATE INDEX IF NOT EXISTS pastoral_care_requests_church_status_idx
    ON public.pastoral_care_requests (church_id, status, submitted_at DESC);
CREATE INDEX IF NOT EXISTS pastoral_care_routes_active_idx
    ON public.pastoral_care_routes (church_id, is_active);
CREATE INDEX IF NOT EXISTS pastoral_care_assignments_recipient_idx
    ON public.pastoral_care_assignments (recipient_profile_id, assignment_status, assigned_at DESC);
CREATE INDEX IF NOT EXISTS pastoral_care_assignments_request_idx
    ON public.pastoral_care_assignments (church_id, request_id);
CREATE INDEX IF NOT EXISTS pastoral_care_events_request_idx
    ON public.pastoral_care_events (church_id, request_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS pastoral_care_requests_retention_idx
    ON public.pastoral_care_requests (retention_expires_at)
    WHERE retention_expires_at IS NOT NULL;

ALTER TABLE public.pastoral_care_intake_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_route_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pastoral_care_retention_scheduler_state ENABLE ROW LEVEL SECURITY;

-- No browser role receives direct table access. All access is through narrowly
-- scoped SECURITY DEFINER RPCs that re-check the current profile and assignment.
REVOKE ALL ON TABLE
    public.pastoral_care_intake_policies,
    public.pastoral_care_requests,
    public.pastoral_care_routes,
    public.pastoral_care_assignments,
    public.pastoral_care_route_audit,
    public.pastoral_care_events,
    public.pastoral_care_retention_scheduler_state
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.can_view_assigned_pastoral_care_request(
    p_request_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_church_id uuid;
    v_profile_role text;
    v_profile_status text;
    v_is_blocked boolean;
    v_church_status text;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT p.church_id, p.role, p.status, COALESCE(p.is_blocked, false)
      INTO v_profile_church_id, v_profile_role, v_profile_status, v_is_blocked
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    IF NOT FOUND
       OR v_profile_role IS DISTINCT FROM 'pastor'
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE
       OR v_profile_church_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = v_profile_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM public.pastoral_care_assignments AS a
          JOIN public.pastoral_care_requests AS r
            ON r.id = a.request_id
           AND r.church_id = a.church_id
         WHERE a.request_id = p_request_id
           AND a.recipient_profile_id = v_actor_id
           AND a.church_id = v_profile_church_id
           AND a.assignment_status IN ('assigned', 'contacted')
           AND r.status IN ('assigned', 'contacted')
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_pastoral_care_configuration(
    p_church_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN
        RETURN false;
    END IF;

    -- Do not inherit the platform-wide Super Admin bypass in the generic
    -- church-content helper. Pastoral consent and routing are managed by the
    -- Church Admin appointed to this approved church only.
    RETURN EXISTS (
        SELECT 1
          FROM public.profiles AS p
          JOIN public.churches AS c ON c.id = p.church_id
         WHERE p.id = auth.uid()
           AND p.church_id = p_church_id
           AND p.role = 'church_admin'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND c.status = 'approved'
           AND public.can_manage_church_content(p_church_id) IS TRUE
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.is_pastoral_care_retention_ready()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.pastoral_care_retention_scheduler_state AS scheduler
         WHERE scheduler.id = 1
           AND scheduler.is_configured IS TRUE
           AND scheduler.last_successful_run_at >=
               pg_catalog.statement_timestamp() - interval '48 hours'
    );
$function$;

CREATE OR REPLACE FUNCTION public.set_pastoral_care_retention_scheduler_configured(
    p_is_configured boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted service role may attest to retention scheduler configuration.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_configured IS NULL THEN
        RAISE EXCEPTION 'A configured or disabled scheduler state is required.'
            USING ERRCODE = '22023';
    END IF;

    UPDATE public.pastoral_care_retention_scheduler_state
       SET is_configured = p_is_configured,
           last_successful_run_at = CASE
               WHEN p_is_configured THEN last_successful_run_at
               ELSE NULL
           END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = 1;

    IF p_is_configured IS FALSE THEN
        UPDATE public.pastoral_care_intake_policies
           SET is_enabled = false,
               updated_at = pg_catalog.clock_timestamp();
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_pastoral_care_intake_policy(
    p_church_id uuid,
    p_is_enabled boolean,
    p_consent_version text DEFAULT NULL,
    p_consent_text text DEFAULT NULL,
    p_retention_days integer DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_status text;
    v_existing_consent_version text;
    v_existing_consent_text text;
    v_existing_retention_days integer;
    v_existing_policy_found boolean := false;
BEGIN
    IF auth.uid() IS NULL
       OR p_church_id IS NULL
       OR p_is_enabled IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and an enabled/disabled choice are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Church Admin may configure pastoral-care intake.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Pastoral-care intake can only be configured for an approved church.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_enabled IS TRUE AND (
        p_consent_version IS NULL
        OR pg_catalog.length(pg_catalog.btrim(p_consent_version)) NOT BETWEEN 1 AND 64
        OR p_consent_text IS NULL
        OR pg_catalog.length(pg_catalog.btrim(p_consent_text)) NOT BETWEEN 60 AND 2000
        OR p_retention_days IS NULL
        OR p_retention_days NOT BETWEEN 30 AND 3650
    ) THEN
        RAISE EXCEPTION 'Enabling intake requires a consent version, clear consent notice and retention period of 30–3650 days.'
            USING ERRCODE = '22023';
    END IF;

    IF p_is_enabled IS TRUE THEN
        SELECT policy.consent_version, policy.consent_text, policy.retention_days
          INTO v_existing_consent_version, v_existing_consent_text, v_existing_retention_days
          FROM public.pastoral_care_intake_policies AS policy
         WHERE policy.church_id = p_church_id
         FOR UPDATE;

        v_existing_policy_found := FOUND;

        IF v_existing_policy_found
           AND (
               v_existing_consent_text IS DISTINCT FROM pg_catalog.btrim(p_consent_text)
               OR v_existing_retention_days IS DISTINCT FROM p_retention_days
           )
           AND v_existing_consent_version IS NOT DISTINCT FROM pg_catalog.btrim(p_consent_version) THEN
            RAISE EXCEPTION 'Changing the privacy notice or retention period requires a new consent version.'
                USING ERRCODE = '22023';
        END IF;
    END IF;

    IF p_is_enabled IS TRUE AND NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.church_id = p_church_id
           AND pastor.role = 'pastor'
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
         WHERE route.church_id = p_church_id
           AND route.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'Assign at least one active, unblocked Pastor before enabling pastoral-care intake.'
            USING ERRCODE = '55000';
    END IF;

    IF p_is_enabled IS TRUE
       AND NOT public.is_pastoral_care_retention_ready() THEN
        RAISE EXCEPTION 'The scheduled retention purge is not configured or has not completed successfully in the last 48 hours.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.pastoral_care_intake_policies AS existing (
        church_id, is_enabled, consent_version, consent_text,
        retention_days, updated_by, updated_at
    )
    VALUES (
        p_church_id,
        p_is_enabled,
        CASE WHEN p_is_enabled THEN pg_catalog.btrim(p_consent_version) ELSE NULL END,
        CASE WHEN p_is_enabled THEN pg_catalog.btrim(p_consent_text) ELSE NULL END,
        CASE WHEN p_is_enabled THEN p_retention_days ELSE NULL END,
        auth.uid(),
        pg_catalog.clock_timestamp()
    )
    ON CONFLICT (church_id) DO UPDATE
       SET is_enabled = EXCLUDED.is_enabled,
           consent_version = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.consent_version ELSE existing.consent_version END,
           consent_text = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.consent_text ELSE existing.consent_text END,
           retention_days = CASE WHEN EXCLUDED.is_enabled THEN EXCLUDED.retention_days ELSE existing.retention_days END,
           updated_by = EXCLUDED.updated_by,
           updated_at = EXCLUDED.updated_at;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_intake_policy()
RETURNS TABLE (
    is_enabled boolean,
    consent_version text,
    consent_text text,
    retention_days integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = auth.uid()
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'An active, unblocked church member account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.churches AS c
         WHERE c.id = v_church_id AND c.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'An approved church membership is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        (COALESCE(s.is_enabled, false) AND public.is_pastoral_care_retention_ready()),
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.consent_version ELSE NULL END,
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.consent_text ELSE NULL END,
        CASE WHEN s.is_enabled AND public.is_pastoral_care_retention_ready() THEN s.retention_days ELSE NULL END
    FROM (SELECT v_church_id AS church_id) AS current_church
    LEFT JOIN public.pastoral_care_intake_policies AS s
      ON s.church_id = current_church.church_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_admin_policy(
    p_church_id uuid
)
RETURNS TABLE (
    is_enabled boolean,
    consent_version text,
    consent_text text,
    retention_days integer,
    retention_job_ready boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Only this approved church''s active Church Admin may view its Pastoral Care policy.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT (COALESCE(policy.is_enabled, false) AND public.is_pastoral_care_retention_ready()),
           policy.consent_version,
           policy.consent_text,
           policy.retention_days,
           public.is_pastoral_care_retention_ready()
      FROM (SELECT p_church_id AS church_id) AS current_church
      LEFT JOIN public.pastoral_care_intake_policies AS policy
        ON policy.church_id = current_church.church_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_routes(p_church_id uuid)
RETURNS TABLE (
    pastor_profile_id uuid,
    full_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Not authorized to view pastoral-care routes for this church.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.pastor_profile_id, p.full_name::text
      FROM public.pastoral_care_routes AS r
      JOIN public.profiles AS p ON p.id = r.pastor_profile_id
     WHERE r.church_id = p_church_id
       AND r.is_active IS TRUE
       AND p.church_id = p_church_id
       AND p.role = 'pastor'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY p.full_name NULLS LAST;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pastoral_care_route_roster()
RETURNS TABLE (
    profile_id uuid,
    full_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_church_id IS NULL
       OR NOT public.can_manage_pastoral_care_configuration(v_church_id) THEN
        RAISE EXCEPTION 'Only this approved church''s active Church Admin may view its Pastoral Care roster.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name::text
      FROM public.profiles AS p
     WHERE p.church_id = v_church_id
       AND p.role = 'pastor'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY p.full_name NULLS LAST, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_pastoral_care_routes(
    p_church_id uuid,
    p_pastor_profile_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_profile_id uuid;
    v_route_count integer := 0;
    v_church_status text;
    v_changed public.pastoral_care_routes%ROWTYPE;
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Church Admin may configure pastoral-care routes.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Pastoral-care routes require an approved church.'
            USING ERRCODE = '42501';
    END IF;

    IF COALESCE(pg_catalog.cardinality(p_pastor_profile_ids), 0) > 25 THEN
        RAISE EXCEPTION 'A church may assign at most 25 Pastors to pastoral care.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
         GROUP BY selected.profile_id
        HAVING pg_catalog.count(*) > 1
    ) THEN
        RAISE EXCEPTION 'A Pastor may be selected only once.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
          LEFT JOIN public.profiles AS p
            ON p.id = selected.profile_id
           AND p.church_id = p_church_id
           AND p.role = 'pastor'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
         WHERE p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'Every recipient must be an active, unblocked Pastor in this church.'
            USING ERRCODE = '42501';
    END IF;

    WITH removed AS (
        UPDATE public.pastoral_care_routes AS r
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE r.church_id = p_church_id
           AND r.is_active IS TRUE
           AND NOT (
               r.pastor_profile_id = ANY(
                   COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])
               )
           )
        RETURNING r.church_id, r.pastor_profile_id
    )
    INSERT INTO public.pastoral_care_route_audit (
        church_id, recipient_profile_id, action, actor_id
    )
    SELECT removed.church_id, removed.pastor_profile_id, 'removed', auth.uid()
      FROM removed;

    FOREACH v_profile_id IN ARRAY COALESCE(p_pastor_profile_ids, ARRAY[]::uuid[])
    LOOP
        INSERT INTO public.pastoral_care_routes AS existing (
            church_id, pastor_profile_id, is_active, created_by, updated_at
        )
        VALUES (
            p_church_id, v_profile_id, true, auth.uid(), pg_catalog.clock_timestamp()
        )
        ON CONFLICT (church_id, pastor_profile_id) DO UPDATE
           SET is_active = true,
               updated_at = pg_catalog.clock_timestamp()
         WHERE existing.is_active IS FALSE
        RETURNING * INTO v_changed;

        IF FOUND THEN
            INSERT INTO public.pastoral_care_route_audit (
                church_id, recipient_profile_id, action, actor_id
            )
            VALUES (p_church_id, v_profile_id, 'assigned', auth.uid());

            INSERT INTO public.pastoral_care_events (
                church_id, request_id, actor_id, event_type
            )
            SELECT r.church_id, r.id, auth.uid(), 'route_assigned'
              FROM public.pastoral_care_requests AS r
             WHERE r.church_id = p_church_id
               AND r.status IN ('submitted', 'assigned', 'contacted');
        END IF;

        v_route_count := v_route_count + 1;
    END LOOP;

    -- Revoke access for removed recipients; retain request history.
    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
     WHERE a.church_id = p_church_id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND NOT EXISTS (
           SELECT 1 FROM public.pastoral_care_routes AS r
            WHERE r.church_id = a.church_id
              AND r.pastor_profile_id = a.recipient_profile_id
              AND r.is_active IS TRUE
       )
       AND EXISTS (
           SELECT 1 FROM public.pastoral_care_requests AS request_row
            WHERE request_row.id = a.request_id
              AND request_row.status IN ('submitted', 'assigned', 'contacted')
       );

    -- Newly configured Pastors receive an assignment snapshot for each open
    -- request. Closed historical assignments can be reactivated only while
    -- the underlying request remains open.
    INSERT INTO public.pastoral_care_assignments AS existing (
        church_id, request_id, recipient_profile_id, assignment_status, assigned_at
    )
    SELECT r.church_id, r.id, route.pastor_profile_id, 'assigned', pg_catalog.clock_timestamp()
      FROM public.pastoral_care_requests AS r
      JOIN public.pastoral_care_routes AS route
        ON route.church_id = r.church_id
       AND route.is_active IS TRUE
      JOIN public.profiles AS p
        ON p.id = route.pastor_profile_id
       AND p.church_id = r.church_id
       AND p.role = 'pastor'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     WHERE r.church_id = p_church_id
       AND r.status IN ('submitted', 'assigned', 'contacted')
    ON CONFLICT (church_id, request_id, recipient_profile_id) DO UPDATE
       SET assignment_status = 'assigned',
           assigned_at = pg_catalog.clock_timestamp()
     WHERE existing.assignment_status = 'closed';

    UPDATE public.pastoral_care_requests AS r
       SET status = 'assigned',
           updated_at = pg_catalog.clock_timestamp()
     WHERE r.church_id = p_church_id
       AND r.status = 'submitted'
       AND EXISTS (
           SELECT 1 FROM public.pastoral_care_assignments AS a
            WHERE a.request_id = r.id
              AND a.assignment_status IN ('assigned', 'contacted')
       );

    -- Intake cannot remain enabled without at least one eligible Pastor.
    -- Requiring a fresh Admin enable action after the last route is removed
    -- prevents members submitting requests into an unattended queue.
    IF NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.church_id = p_church_id
           AND pastor.role = 'pastor'
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
         WHERE route.church_id = p_church_id
           AND route.is_active IS TRUE
    ) THEN
        UPDATE public.pastoral_care_intake_policies AS policy
           SET is_enabled = false,
               updated_by = auth.uid(),
               updated_at = pg_catalog.clock_timestamp()
         WHERE policy.church_id = p_church_id
           AND policy.is_enabled IS TRUE;
    END IF;

    RETURN v_route_count;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_pastoral_care_request(
    p_category text,
    p_consent_version text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_church_status text;
    v_policy public.pastoral_care_intake_policies%ROWTYPE;
    v_request_id uuid;
    v_assignment_count integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_category IS NULL OR p_category NOT IN (
        'home_visit', 'bereavement_support', 'practical_support', 'pastoral_follow_up'
    ) THEN
        RAISE EXCEPTION 'Choose one of the available pastoral-care request categories.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, c.status
      INTO v_church_id, v_church_status
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_church_id IS NULL
       OR v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'An active membership in an approved church is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_policy
      FROM public.pastoral_care_intake_policies AS policy
     WHERE policy.church_id = v_church_id
       AND policy.is_enabled IS TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pastoral-care requests are not enabled by your church yet.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT public.is_pastoral_care_retention_ready() THEN
        RAISE EXCEPTION 'Pastoral-care intake is unavailable because the scheduled retention service is not healthy.'
            USING ERRCODE = '55000';
    END IF;

    IF p_consent_version IS DISTINCT FROM v_policy.consent_version THEN
        RAISE EXCEPTION 'Please review and accept the current pastoral-care privacy notice.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.pastoral_care_routes AS route
          JOIN public.profiles AS pastor
            ON pastor.id = route.pastor_profile_id
           AND pastor.church_id = v_church_id
           AND pastor.role = 'pastor'
           AND pastor.status = 'active'
           AND COALESCE(pastor.is_blocked, false) IS FALSE
         WHERE route.church_id = v_church_id
           AND route.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'Your church has not configured an eligible pastoral-care recipient yet.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.pastoral_care_requests (
        church_id, requester_profile_id, category, status, consent_version,
        consent_text_snapshot, retention_days_snapshot, consented_at
    )
    VALUES (
        v_church_id, v_actor_id, p_category, 'submitted',
        v_policy.consent_version, v_policy.consent_text, v_policy.retention_days,
        pg_catalog.clock_timestamp()
    )
    RETURNING id INTO v_request_id;

    INSERT INTO public.pastoral_care_assignments (
        church_id, request_id, recipient_profile_id, assignment_status
    )
    SELECT v_church_id, v_request_id, route.pastor_profile_id, 'assigned'
      FROM public.pastoral_care_routes AS route
      JOIN public.profiles AS pastor
        ON pastor.id = route.pastor_profile_id
       AND pastor.church_id = v_church_id
       AND pastor.role = 'pastor'
       AND pastor.status = 'active'
       AND COALESCE(pastor.is_blocked, false) IS FALSE
     WHERE route.church_id = v_church_id
       AND route.is_active IS TRUE
    ON CONFLICT (church_id, request_id, recipient_profile_id) DO NOTHING;

    GET DIAGNOSTICS v_assignment_count = ROW_COUNT;
    IF v_assignment_count = 0 THEN
        RAISE EXCEPTION 'No eligible Pastor could receive this request. Please contact your Church Admin.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.pastoral_care_requests
       SET status = 'assigned',
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = v_request_id;

    INSERT INTO public.pastoral_care_events (
        church_id, request_id, actor_id, event_type
    )
    VALUES (v_church_id, v_request_id, v_actor_id, 'submitted');

    RETURN v_request_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_requests()
RETURNS TABLE (
    request_id uuid,
    category text,
    request_status text,
    submitted_at timestamptz,
    can_withdraw boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.profiles AS p
         WHERE p.id = v_actor_id
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'An active, unblocked member account is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.id, r.category, r.status, r.submitted_at,
           (r.status IN ('submitted', 'assigned', 'contacted')) AS can_withdraw
      FROM public.pastoral_care_requests AS r
      JOIN public.profiles AS p
        ON p.id = r.requester_profile_id
       AND p.id = v_actor_id
       AND p.church_id = r.church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY r.submitted_at DESC, r.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.withdraw_my_pastoral_care_request(
    p_request_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_status text;
    v_retention_days integer;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a request are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id, r.status, r.retention_days_snapshot
      INTO v_church_id, v_status, v_retention_days
      FROM public.pastoral_care_requests AS r
      JOIN public.profiles AS p
        ON p.id = r.requester_profile_id
       AND p.id = v_actor_id
       AND p.church_id = r.church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     WHERE r.id = p_request_id
     FOR UPDATE OF r;

    IF NOT FOUND OR v_status NOT IN ('submitted', 'assigned', 'contacted') THEN
        RAISE EXCEPTION 'This request is unavailable or can no longer be withdrawn.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.pastoral_care_requests
       SET status = 'withdrawn',
           updated_at = pg_catalog.clock_timestamp(),
           retention_expires_at = pg_catalog.clock_timestamp()
               + pg_catalog.make_interval(days => v_retention_days)
     WHERE id = p_request_id
       AND requester_profile_id = v_actor_id
       AND status IN ('submitted', 'assigned', 'contacted');

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'The request changed before it could be withdrawn.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.pastoral_care_assignments
       SET assignment_status = 'closed'
     WHERE request_id = p_request_id
       AND assignment_status IN ('assigned', 'contacted');

    INSERT INTO public.pastoral_care_events (
        church_id, request_id, actor_id, event_type
    )
    VALUES (v_church_id, p_request_id, v_actor_id, 'withdrawn');
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_pastoral_care_inbox()
RETURNS TABLE (
    assignment_id uuid,
    request_id uuid,
    church_id uuid,
    church_name text,
    requester_name text,
    category text,
    request_status text,
    assignment_status text,
    submitted_at timestamptz,
    assigned_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.role INTO v_role
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_role IS DISTINCT FROM 'pastor' THEN
        RAISE EXCEPTION 'Only an active, unblocked Pastor may access this queue.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT a.id, r.id, r.church_id, c.name::text,
           COALESCE(NULLIF(requester.full_name, ''), 'Member')::text,
           r.category, r.status, a.assignment_status, r.submitted_at, a.assigned_at
      FROM public.pastoral_care_assignments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
      JOIN public.churches AS c ON c.id = r.church_id
      LEFT JOIN public.profiles AS requester
        ON requester.id = r.requester_profile_id
     WHERE a.recipient_profile_id = v_actor_id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND public.can_view_assigned_pastoral_care_request(r.id)
     ORDER BY r.submitted_at DESC, a.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_my_pastoral_care_assignment_status(
    p_assignment_id uuid,
    p_new_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request_id uuid;
    v_church_id uuid;
    v_request_status text;
    v_retention_days integer;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL
       OR p_assignment_id IS NULL
       OR p_new_status NOT IN ('contacted', 'closed') THEN
        RAISE EXCEPTION 'Choose a valid assignment and Contacted or Closed status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.request_id, a.church_id, r.status, r.retention_days_snapshot
      INTO v_request_id, v_church_id, v_request_status, v_retention_days
      FROM public.pastoral_care_assignments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
     WHERE a.id = p_assignment_id
       AND a.recipient_profile_id = v_actor_id
       AND a.assignment_status IN ('assigned', 'contacted')
     FOR UPDATE OF a, r;

    IF NOT FOUND
       OR NOT public.can_view_assigned_pastoral_care_request(v_request_id) THEN
        RAISE EXCEPTION 'You are not authorized to update this exact assigned pastoral-care request.'
            USING ERRCODE = '42501';
    END IF;

    IF v_request_status NOT IN ('assigned', 'contacted') THEN
        RAISE EXCEPTION 'This pastoral-care request is no longer open.'
            USING ERRCODE = '55000';
    END IF;

    IF p_new_status = 'contacted' THEN
        UPDATE public.pastoral_care_requests
           SET status = 'contacted',
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_request_id
           AND status IN ('assigned', 'contacted');

        UPDATE public.pastoral_care_assignments
           SET assignment_status = 'contacted'
         WHERE id = p_assignment_id
           AND recipient_profile_id = v_actor_id
           AND assignment_status IN ('assigned', 'contacted');
    ELSE
        UPDATE public.pastoral_care_requests
           SET status = 'closed',
               updated_at = pg_catalog.clock_timestamp(),
               retention_expires_at = pg_catalog.clock_timestamp()
                   + pg_catalog.make_interval(days => v_retention_days)
         WHERE id = v_request_id
           AND status IN ('assigned', 'contacted');

        UPDATE public.pastoral_care_assignments
           SET assignment_status = 'closed'
         WHERE request_id = v_request_id
           AND assignment_status IN ('assigned', 'contacted');
    END IF;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows < 1 THEN
        RAISE EXCEPTION 'The pastoral-care assignment changed before it could be updated.'
            USING ERRCODE = '55000';
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.audit_pastoral_care_assignment_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_type text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_event_type := 'assigned';
        INSERT INTO public.pastoral_care_events (
            church_id, request_id, assignment_id, actor_id, event_type
        )
        VALUES (
            NEW.church_id, NEW.request_id, NEW.id, auth.uid(), v_event_type
        );
        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, actor_id, church_id, link
        )
        VALUES (
            NEW.recipient_profile_id,
            'Pastoral care request assigned',
            'A pastoral-care request has been assigned to you. Sign in to review your assigned work.',
            false,
            'pastoral_care',
            auth.uid(),
            NEW.church_id,
            '/pastoral-care.html'
        );
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.assignment_status IS NOT DISTINCT FROM NEW.assignment_status THEN
            RETURN NEW;
        END IF;
        v_event_type := CASE NEW.assignment_status
            WHEN 'contacted' THEN 'contacted'
            WHEN 'closed' THEN 'closed'
            ELSE 'assigned'
        END;
        INSERT INTO public.pastoral_care_events (
            church_id, request_id, assignment_id, actor_id, event_type
        )
        VALUES (
            NEW.church_id, NEW.request_id, NEW.id, auth.uid(), v_event_type
        );
        RETURN NEW;
    END IF;
    RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS pastoral_care_assignment_audit_insert
    ON public.pastoral_care_assignments;
CREATE TRIGGER pastoral_care_assignment_audit_insert
    AFTER INSERT ON public.pastoral_care_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_pastoral_care_assignment_change();

DROP TRIGGER IF EXISTS pastoral_care_assignment_audit_update
    ON public.pastoral_care_assignments;
CREATE TRIGGER pastoral_care_assignment_audit_update
    AFTER UPDATE OF assignment_status ON public.pastoral_care_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_pastoral_care_assignment_change();

CREATE OR REPLACE FUNCTION public.sync_pastoral_care_profile_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := COALESCE(auth.uid(), NEW.id);
BEGIN
    WITH revoked AS (
        UPDATE public.pastoral_care_routes AS r
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE r.pastor_profile_id = NEW.id
           AND r.is_active IS TRUE
           AND (
               r.church_id IS DISTINCT FROM NEW.church_id
               OR NEW.role IS DISTINCT FROM 'pastor'
               OR NEW.status IS DISTINCT FROM 'active'
               OR COALESCE(NEW.is_blocked, false) IS TRUE
           )
        RETURNING r.church_id, r.pastor_profile_id
    )
    INSERT INTO public.pastoral_care_route_audit (
        church_id, recipient_profile_id, action, actor_id
    )
    SELECT revoked.church_id, revoked.pastor_profile_id, 'removed', v_actor_id
      FROM revoked;

    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
     WHERE a.recipient_profile_id = NEW.id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND (
           a.church_id IS DISTINCT FROM NEW.church_id
           OR NEW.role IS DISTINCT FROM 'pastor'
           OR NEW.status IS DISTINCT FROM 'active'
           OR COALESCE(NEW.is_blocked, false) IS TRUE
           OR NOT EXISTS (
               SELECT 1 FROM public.pastoral_care_routes AS route
                WHERE route.church_id = a.church_id
                  AND route.pastor_profile_id = NEW.id
                  AND route.is_active IS TRUE
           )
       );

    -- Membership loss or account blocking also closes requests submitted by
    -- this profile. Preserve them only for the retention period snapshotted
    -- when that request was submitted; the former member cannot read or withdraw them.
    WITH closed_requests AS (
        UPDATE public.pastoral_care_requests AS r
           SET status = 'closed',
               updated_at = pg_catalog.clock_timestamp(),
               retention_expires_at = pg_catalog.clock_timestamp()
                   + pg_catalog.make_interval(days => r.retention_days_snapshot)
         WHERE r.requester_profile_id = NEW.id
           AND r.status IN ('submitted', 'assigned', 'contacted')
           AND (
               r.church_id IS DISTINCT FROM NEW.church_id
               OR NEW.status IS DISTINCT FROM 'active'
               OR COALESCE(NEW.is_blocked, false) IS TRUE
           )
        RETURNING r.id
    )
    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
      FROM closed_requests AS closed
     WHERE a.request_id = closed.id
       AND a.assignment_status IN ('assigned', 'contacted');

    -- Revoke service availability when a Pastor change leaves either affected
    -- church with no eligible recipient. The Admin must explicitly enable
    -- intake again after restoring an eligible route.
    UPDATE public.pastoral_care_intake_policies AS policy
       SET is_enabled = false,
           updated_by = v_actor_id,
           updated_at = pg_catalog.clock_timestamp()
     WHERE policy.is_enabled IS TRUE
       AND policy.church_id = ANY(
           ARRAY_REMOVE(ARRAY[OLD.church_id, NEW.church_id]::uuid[], NULL)
       )
       AND NOT EXISTS (
           SELECT 1
             FROM public.pastoral_care_routes AS route
             JOIN public.profiles AS pastor
               ON pastor.id = route.pastor_profile_id
              AND pastor.church_id = route.church_id
              AND pastor.role = 'pastor'
              AND pastor.status = 'active'
              AND COALESCE(pastor.is_blocked, false) IS FALSE
            WHERE route.church_id = policy.church_id
              AND route.is_active IS TRUE
       );

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS pastoral_care_profile_eligibility_sync
    ON public.profiles;
CREATE TRIGGER pastoral_care_profile_eligibility_sync
    AFTER UPDATE OF role, church_id, status, is_blocked
    ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.sync_pastoral_care_profile_eligibility();

CREATE OR REPLACE FUNCTION public.close_pastoral_care_requests_on_profile_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    -- Revoke the deleted Pastor's active routes and close their assignments
    -- before foreign-key cascades remove profile-linked rows. Assignment events
    -- and route audit rows remain available without case narrative.
    WITH revoked_routes AS (
        UPDATE public.pastoral_care_routes AS route
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE route.pastor_profile_id = OLD.id
           AND route.is_active IS TRUE
        RETURNING route.church_id, route.pastor_profile_id
    )
    INSERT INTO public.pastoral_care_route_audit (
        church_id, recipient_profile_id, action, actor_id
    )
    SELECT revoked_routes.church_id, revoked_routes.pastor_profile_id,
           'removed', auth.uid()
      FROM revoked_routes;

    UPDATE public.pastoral_care_assignments AS assignment
       SET assignment_status = 'closed'
     WHERE assignment.recipient_profile_id = OLD.id
       AND assignment.assignment_status IN ('assigned', 'contacted');

    UPDATE public.pastoral_care_intake_policies AS policy
       SET is_enabled = false,
           updated_by = auth.uid(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE policy.church_id = OLD.church_id
       AND policy.is_enabled IS TRUE
       AND NOT EXISTS (
           SELECT 1
             FROM public.pastoral_care_routes AS route
             JOIN public.profiles AS pastor
               ON pastor.id = route.pastor_profile_id
              AND pastor.church_id = route.church_id
              AND pastor.role = 'pastor'
              AND pastor.status = 'active'
              AND COALESCE(pastor.is_blocked, false) IS FALSE
            WHERE route.church_id = policy.church_id
              AND route.is_active IS TRUE
       );

    -- Profile deletion must not leave an active request visible to its former
    -- church team. An open request is anonymized and queued for configured purge.
    WITH closed_requests AS (
        UPDATE public.pastoral_care_requests AS r
           SET requester_profile_id = NULL,
               status = 'closed',
               updated_at = pg_catalog.clock_timestamp(),
               retention_expires_at = pg_catalog.clock_timestamp()
                   + pg_catalog.make_interval(days => r.retention_days_snapshot)
         WHERE r.requester_profile_id = OLD.id
           AND r.status IN ('submitted', 'assigned', 'contacted')
        RETURNING r.id
    )
    UPDATE public.pastoral_care_assignments AS a
       SET assignment_status = 'closed'
      FROM closed_requests AS closed
     WHERE a.request_id = closed.id
       AND a.assignment_status IN ('assigned', 'contacted');

    RETURN OLD;
END;
$function$;

DROP TRIGGER IF EXISTS pastoral_care_profile_delete_cleanup ON public.profiles;
CREATE TRIGGER pastoral_care_profile_delete_cleanup
    BEFORE DELETE ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.close_pastoral_care_requests_on_profile_delete();

CREATE OR REPLACE FUNCTION public.purge_expired_pastoral_care_requests(
    p_limit integer DEFAULT 500
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_deleted integer;
    v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 500), 1), 2000);
    v_scheduler_configured boolean;
    v_previous_successful_run_at timestamptz;
    v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the scheduled service role may purge expired pastoral-care requests.'
            USING ERRCODE = '42501';
    END IF;

    WITH expired AS (
        SELECT r.id, r.church_id
          FROM public.pastoral_care_requests AS r
         WHERE r.status IN ('closed', 'withdrawn')
           AND r.retention_expires_at IS NOT NULL
           AND r.retention_expires_at <= pg_catalog.clock_timestamp()
         ORDER BY r.retention_expires_at, r.id
         LIMIT v_limit
         FOR UPDATE SKIP LOCKED
    ),
    audit AS (
        INSERT INTO public.pastoral_care_events (
            church_id, request_id, actor_id, event_type
        )
        SELECT e.church_id, e.id, NULL, 'purged'
          FROM expired AS e
        RETURNING request_id
    ),
    deleted AS (
        DELETE FROM public.pastoral_care_requests AS r
         USING expired AS e
         WHERE r.id = e.id
        RETURNING r.id
    )
    SELECT pg_catalog.count(*)::integer INTO v_deleted
      FROM deleted;

    -- Serialize scheduler heartbeats. If the previous successful run is
    -- missing or older than 48 hours, fail closed and require each Church
    -- Admin to explicitly re-enable intake after this recovery run.
    SELECT scheduler.is_configured, scheduler.last_successful_run_at
      INTO v_scheduler_configured, v_previous_successful_run_at
      FROM public.pastoral_care_retention_scheduler_state AS scheduler
     WHERE scheduler.id = 1
     FOR UPDATE;

    IF v_scheduler_configured IS TRUE THEN
        IF v_previous_successful_run_at IS NULL
           OR v_previous_successful_run_at < v_now - interval '48 hours' THEN
            UPDATE public.pastoral_care_intake_policies
               SET is_enabled = false,
                   updated_at = v_now;
        END IF;

        UPDATE public.pastoral_care_retention_scheduler_state
           SET last_successful_run_at = v_now,
               updated_at = v_now
         WHERE id = 1
           AND is_configured IS TRUE;
    END IF;

    RETURN COALESCE(v_deleted, 0);
END;
$function$;

-- Function ownership and narrow caller grants.
ALTER FUNCTION public.can_view_assigned_pastoral_care_request(uuid) OWNER TO postgres;
ALTER FUNCTION public.is_pastoral_care_retention_ready() OWNER TO postgres;
ALTER FUNCTION public.set_pastoral_care_retention_scheduler_configured(boolean) OWNER TO postgres;
ALTER FUNCTION public.can_manage_pastoral_care_configuration(uuid) OWNER TO postgres;
ALTER FUNCTION public.set_pastoral_care_intake_policy(uuid, boolean, text, text, integer) OWNER TO postgres;
ALTER FUNCTION public.get_pastoral_care_intake_policy() OWNER TO postgres;
ALTER FUNCTION public.get_pastoral_care_admin_policy(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_pastoral_care_routes(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_pastoral_care_route_roster() OWNER TO postgres;
ALTER FUNCTION public.set_pastoral_care_routes(uuid, uuid[]) OWNER TO postgres;
ALTER FUNCTION public.submit_pastoral_care_request(text, text) OWNER TO postgres;
ALTER FUNCTION public.get_my_pastoral_care_requests() OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_pastoral_care_request(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_pastoral_care_inbox() OWNER TO postgres;
ALTER FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.audit_pastoral_care_assignment_change() OWNER TO postgres;
ALTER FUNCTION public.sync_pastoral_care_profile_eligibility() OWNER TO postgres;
ALTER FUNCTION public.close_pastoral_care_requests_on_profile_delete() OWNER TO postgres;
ALTER FUNCTION public.purge_expired_pastoral_care_requests(integer) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_view_assigned_pastoral_care_request(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_pastoral_care_retention_ready() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_pastoral_care_retention_scheduler_configured(boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_manage_pastoral_care_configuration(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_pastoral_care_intake_policy(uuid, boolean, text, text, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_pastoral_care_intake_policy() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_pastoral_care_admin_policy(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_pastoral_care_routes(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_pastoral_care_route_roster() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_pastoral_care_routes(uuid, uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.submit_pastoral_care_request(text, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_pastoral_care_requests() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_pastoral_care_request(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_pastoral_care_inbox() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.audit_pastoral_care_assignment_change() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sync_pastoral_care_profile_eligibility() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.close_pastoral_care_requests_on_profile_delete() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.purge_expired_pastoral_care_requests(integer) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.set_pastoral_care_intake_policy(uuid, boolean, text, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_intake_policy() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_admin_policy(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_routes(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pastoral_care_route_roster() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_pastoral_care_routes(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_pastoral_care_request(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_pastoral_care_requests() TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_pastoral_care_request(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_pastoral_care_inbox() TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.purge_expired_pastoral_care_requests(integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.set_pastoral_care_retention_scheduler_configured(boolean) TO service_role;

COMMENT ON TABLE public.pastoral_care_requests IS
    'Restricted adult, non-clinical pastoral-care intake metadata. Consent notice and retention days are snapshotted per request; no free-text narrative, clinical or child data is stored.';
COMMENT ON TABLE public.pastoral_care_assignments IS
    'Pastor-only exact-request assignments for the restricted pastoral-care workflow.';
COMMENT ON TABLE public.pastoral_care_events IS
    'Metadata-only audit events for pastoral-care request lifecycle and access; never store request narrative or contact details.';
COMMENT ON TABLE public.pastoral_care_retention_scheduler_state IS
    'Service-role-only attestation and last-success heartbeat for the recurring pastoral-care retention purge; defaults to not configured.';
COMMENT ON FUNCTION public.is_pastoral_care_retention_ready() IS
    'Internal fail-closed readiness check: scheduler must be configured and a successful purge heartbeat must be no older than 48 hours.';
COMMENT ON FUNCTION public.set_pastoral_care_retention_scheduler_configured(boolean) IS
    'Service-role-only attestation to scheduler installation. Disabling the scheduler clears heartbeat and disables all pastoral-care intake policies.';
COMMENT ON FUNCTION public.submit_pastoral_care_request(text, text) IS
    'Creates a request only for the authenticated active profile''s own approved church, after consent version and enabled-policy checks; snapshots only active same-church Pastor routes.';
COMMENT ON FUNCTION public.get_my_pastoral_care_inbox() IS
    'Returns only the exact pastoral-care requests currently assigned to the authenticated active Pastor; does not return contact details or notes.';
COMMENT ON FUNCTION public.purge_expired_pastoral_care_requests(integer) IS
    'Service-role-only bounded retention purge for closed or withdrawn pastoral-care requests whose configured retention period has expired.';

COMMIT;
