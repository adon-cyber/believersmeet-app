BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

-- BelieversMeet: Church Admin appointments, Pastor/Deacon roles and
-- explicitly assigned pastoral / diaconate request routing.
-- This migration does not appoint any existing account or configure routes.

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Run this migration as postgres.';
    END IF;

    IF pg_catalog.to_regclass('public.profiles') IS NULL
       OR pg_catalog.to_regclass('public.churches') IS NULL
       OR pg_catalog.to_regclass('public.conversion_requests') IS NULL
       OR pg_catalog.to_regclass('public.prayer_requests') IS NULL
       OR pg_catalog.to_regclass('public.counseling_appointments') IS NULL
       OR pg_catalog.to_regclass('public.church_leaders') IS NULL
       OR pg_catalog.to_regclass('public.notifications') IS NULL THEN
        RAISE EXCEPTION 'Required church, profile and request tables are missing.';
    END IF;

    IF pg_catalog.to_regprocedure('public.assign_profile_role(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.can_manage_church_content(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Required protected role/permission functions are missing.';
    END IF;
END;
$preflight$;

-- -------------------------------------------------------------------------
-- 0. Link public leadership cards to real, appointed profile accounts.
-- The display table remains public-readable through its existing approved-
-- church policy, but publication can only be managed by the Church Admin.
-- Legacy unlinked cards are preserved.
-- -------------------------------------------------------------------------

ALTER TABLE public.church_leaders
    ADD COLUMN IF NOT EXISTS profile_id uuid;

ALTER TABLE public.church_leaders
    DROP CONSTRAINT IF EXISTS church_leaders_profile_id_fkey;
ALTER TABLE public.church_leaders
    ADD CONSTRAINT church_leaders_profile_id_fkey
    FOREIGN KEY (profile_id) REFERENCES public.profiles(id)
    ON DELETE CASCADE;

CREATE UNIQUE INDEX IF NOT EXISTS church_leaders_church_profile_uk
    ON public.church_leaders (church_id, profile_id)
    WHERE profile_id IS NOT NULL;

-- -------------------------------------------------------------------------
-- 1. Persist the church scope on counseling requests.
-- Existing submission RPCs derive identity from auth.uid(); this trigger
-- derives church_id from that same authenticated profile, never from a
-- browser-supplied church identifier.
-- -------------------------------------------------------------------------

ALTER TABLE public.counseling_appointments
    ADD COLUMN IF NOT EXISTS church_id uuid;

UPDATE public.counseling_appointments AS ca
   SET church_id = p.church_id
  FROM public.profiles AS p
 WHERE p.id = ca.user_id
   AND ca.church_id IS NULL
   AND p.church_id IS NOT NULL;

DO $counseling_fk$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint
         WHERE conrelid = 'public.counseling_appointments'::regclass
           AND conname = 'counseling_appointments_church_id_fkey'
    ) THEN
        ALTER TABLE public.counseling_appointments
            ADD CONSTRAINT counseling_appointments_church_id_fkey
            FOREIGN KEY (church_id) REFERENCES public.churches(id)
            ON DELETE RESTRICT;
    END IF;
END;
$counseling_fk$;

CREATE INDEX IF NOT EXISTS counseling_appointments_church_date_idx
    ON public.counseling_appointments (church_id, appointment_date DESC);

CREATE OR REPLACE FUNCTION public.set_counseling_appointment_church_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_profile_church_id uuid;
BEGIN
    SELECT p.church_id
      INTO v_profile_church_id
      FROM public.profiles AS p
     WHERE p.id = NEW.user_id;

    IF NOT FOUND OR v_profile_church_id IS NULL THEN
        RAISE EXCEPTION 'A church-linked member profile is required for counseling.'
            USING ERRCODE = '42501';
    END IF;

    IF NEW.church_id IS NOT NULL
       AND NEW.church_id IS DISTINCT FROM v_profile_church_id THEN
        RAISE EXCEPTION 'The counseling request church must match the member profile.'
            USING ERRCODE = '42501';
    END IF;

    NEW.church_id := v_profile_church_id;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.set_counseling_appointment_church_scope() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_counseling_appointment_church_scope()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS counseling_appointments_set_church_scope
    ON public.counseling_appointments;
CREATE TRIGGER counseling_appointments_set_church_scope
    BEFORE INSERT ON public.counseling_appointments
    FOR EACH ROW
    EXECUTE FUNCTION public.set_counseling_appointment_church_scope();

-- -------------------------------------------------------------------------
-- 2. Add Deacon to the existing protected church staff role assignment path.
-- Church Admins can appoint Pastor and Deacon accounts only inside their own
-- approved church. Only the Super Admin can appoint/change Church Admins.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.assign_profile_role(
    p_target_profile_id uuid,
    p_new_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_role text;
    v_actor_church_id uuid;
    v_actor_status text;
    v_actor_is_blocked boolean;
    v_actor_church_status text;
    v_target_role text;
    v_target_church_id uuid;
    v_target_status text;
    v_target_is_blocked boolean;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.';
    END IF;

    IF p_target_profile_id IS NULL OR p_new_role IS NULL THEN
        RAISE EXCEPTION 'Target profile and new role are required.';
    END IF;

    IF p_new_role NOT IN (
        'church_admin', 'finance', 'pastor', 'deacon', 'member'
    ) THEN
        RAISE EXCEPTION 'This role is not permitted.';
    END IF;

    SELECT p.role, p.church_id, p.status, COALESCE(p.is_blocked, false)
      INTO v_actor_role, v_actor_church_id, v_actor_status, v_actor_is_blocked
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Actor profile not found.';
    END IF;

    SELECT p.role, p.church_id, p.status, COALESCE(p.is_blocked, false)
      INTO v_target_role, v_target_church_id, v_target_status, v_target_is_blocked
      FROM public.profiles AS p
     WHERE p.id = p_target_profile_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target profile not found.';
    END IF;

    IF public.is_platform_admin(p_target_profile_id) THEN
        RAISE EXCEPTION 'The Super Admin account cannot be changed.';
    END IF;

    -- Pastors, Deacons and Finance users must be active and unblocked at
    -- appointment time. Demotion to member remains possible for cleanup.
    IF p_new_role IN ('pastor', 'deacon', 'finance')
       AND (
           v_target_status IS DISTINCT FROM 'active'
           OR v_target_is_blocked IS DISTINCT FROM false
       ) THEN
        RAISE EXCEPTION 'Only an active, unblocked church member may receive this role.'
            USING ERRCODE = '42501';
    END IF;

    IF p_target_profile_id = v_actor_id THEN
        RAISE EXCEPTION 'You cannot change your own role.';
    END IF;

    IF public.is_super_admin() THEN
        NULL;
    ELSIF v_actor_role = 'church_admin' THEN
        IF v_actor_status IS DISTINCT FROM 'active'
           OR v_actor_is_blocked IS DISTINCT FROM false THEN
            RAISE EXCEPTION
                'An active, unblocked Church Admin account is required.';
        END IF;

        SELECT c.status
          INTO v_actor_church_status
          FROM public.churches AS c
         WHERE c.id = v_actor_church_id;

        IF v_actor_church_id IS NULL
           OR v_actor_church_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION
                'Church Admin access requires an approved assigned church.';
        END IF;

        IF v_target_church_id IS DISTINCT FROM v_actor_church_id THEN
            RAISE EXCEPTION
                'Church Admins may manage only profiles in their own church.';
        END IF;

        IF p_new_role = 'church_admin'
           OR v_target_role IN ('church_admin', 'super_admin') THEN
            RAISE EXCEPTION
                'Only the Super Admin may appoint or change Church Admins.';
        END IF;
    ELSE
        RAISE EXCEPTION 'You are not authorized to assign roles.';
    END IF;

    IF NOT public.is_super_admin() THEN
        INSERT INTO private.profile_role_authorizations (
            backend_pid, transaction_id, actor_id, target_profile_id, new_role
        )
        VALUES (
            pg_catalog.pg_backend_pid(),
            pg_catalog.txid_current(),
            v_actor_id,
            p_target_profile_id,
            p_new_role
        );
    END IF;

    UPDATE public.profiles
       SET role = p_new_role
     WHERE id = p_target_profile_id;

    INSERT INTO public.role_audit_log (
        actor_id, target_profile_id, church_id, old_role, new_role, action
    )
    VALUES (
        v_actor_id,
        p_target_profile_id,
        v_target_church_id,
        v_target_role,
        p_new_role,
        'role_change'
    );
END;
$function$;

ALTER FUNCTION public.assign_profile_role(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.assign_profile_role(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assign_profile_role(uuid, text)
    TO authenticated;

-- -------------------------------------------------------------------------
-- 3. Routing configuration and immutable request-assignment snapshots.
-- Public leadership cards are not authorization. Recipients must be active
-- profile accounts in the same church with an explicit Pastor/Deacon role.
-- -------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.church_request_routes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_type text NOT NULL
        CHECK (request_type IN (
            'new_believer', 'prayer_guidance', 'prayer_request', 'counseling'
        )),
    recipient_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    is_active boolean NOT NULL DEFAULT true,
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (church_id, request_type, recipient_profile_id)
);

CREATE TABLE IF NOT EXISTS public.church_request_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_type text NOT NULL
        CHECK (request_type IN (
            'new_believer', 'prayer_guidance', 'prayer_request', 'counseling'
        )),
    request_id uuid NOT NULL,
    recipient_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    assignment_status text NOT NULL DEFAULT 'assigned'
        CHECK (assignment_status IN ('assigned', 'contacted', 'closed')),
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (church_id, request_type, request_id, recipient_profile_id)
);

CREATE TABLE IF NOT EXISTS public.church_request_route_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    request_type text NOT NULL
        CHECK (request_type IN (
            'new_believer', 'prayer_guidance', 'prayer_request', 'counseling'
        )),
    -- Preserve historical identity without blocking account deletion.
    recipient_profile_id uuid NOT NULL,
    action text NOT NULL CHECK (action IN ('assigned', 'removed')),
    actor_id uuid NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE INDEX IF NOT EXISTS church_request_routes_church_type_active_idx
    ON public.church_request_routes (church_id, request_type, is_active);

CREATE INDEX IF NOT EXISTS church_request_assignments_recipient_status_idx
    ON public.church_request_assignments (
        recipient_profile_id, assignment_status, assigned_at DESC
    );

CREATE INDEX IF NOT EXISTS church_request_assignments_request_idx
    ON public.church_request_assignments (church_id, request_type, request_id);

ALTER TABLE public.church_request_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_request_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_request_route_audit ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS church_request_routes_admin_read
    ON public.church_request_routes;
CREATE POLICY church_request_routes_admin_read
    ON public.church_request_routes
    FOR SELECT TO authenticated
    USING (public.can_manage_church_content(church_id));

DROP POLICY IF EXISTS church_request_assignments_assigned_or_admin_read
    ON public.church_request_assignments;
CREATE POLICY church_request_assignments_assigned_or_admin_read
    ON public.church_request_assignments
    FOR SELECT TO authenticated
    USING (public.can_manage_church_content(church_id));

DROP POLICY IF EXISTS church_request_route_audit_admin_read
    ON public.church_request_route_audit;
CREATE POLICY church_request_route_audit_admin_read
    ON public.church_request_route_audit
    FOR SELECT TO authenticated
    USING (public.can_manage_church_content(church_id));

REVOKE ALL ON TABLE public.church_request_routes
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.church_request_assignments
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.church_request_route_audit
    FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.church_request_routes,
    public.church_request_assignments,
    public.church_request_route_audit
TO authenticated;

-- -------------------------------------------------------------------------
-- 4. Assignment authorization. A Pastor or Deacon sees a request only when
-- an assignment snapshot exists for that profile, church and request.
-- Deacons never receive confidential prayer requests or counseling.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.can_view_assigned_church_request(
    p_church_id uuid,
    p_request_type text,
    p_request_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text;
    v_profile_church_id uuid;
    v_profile_status text;
    v_is_blocked boolean;
    v_church_status text;
    v_is_private boolean;
BEGIN
    IF auth.uid() IS NULL
       OR p_church_id IS NULL
       OR p_request_type IS NULL
       OR p_request_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT p.role, p.church_id, p.status, COALESCE(p.is_blocked, false)
      INTO v_role, v_profile_church_id, v_profile_status, v_is_blocked
      FROM public.profiles AS p
     WHERE p.id = auth.uid();

    IF NOT FOUND
       OR v_profile_church_id IS DISTINCT FROM p_church_id
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE
       OR v_role IS NULL
       OR v_role NOT IN ('pastor', 'deacon') THEN
        RETURN false;
    END IF;

    SELECT c.status
      INTO v_church_status
      FROM public.churches AS c
     WHERE c.id = p_church_id;

    IF v_church_status IS DISTINCT FROM 'approved' THEN
        RETURN false;
    END IF;

    IF p_request_type = 'counseling' AND v_role IS DISTINCT FROM 'pastor' THEN
        RETURN false;
    END IF;

    IF p_request_type = 'prayer_request' THEN
        SELECT COALESCE(pr.is_private, false)
          INTO v_is_private
          FROM public.prayer_requests AS pr
         WHERE pr.id = p_request_id
           AND pr.church_id = p_church_id
           AND COALESCE(pr.is_testimony, false) IS FALSE;

        IF NOT FOUND OR (v_is_private IS TRUE AND v_role IS DISTINCT FROM 'pastor') THEN
            RETURN false;
        END IF;
    ELSIF p_request_type IN ('new_believer', 'prayer_guidance') THEN
        IF NOT EXISTS (
            SELECT 1
              FROM public.conversion_requests AS cr
             WHERE cr.id = p_request_id
               AND cr.church_id = p_church_id
               AND (
                   (p_request_type = 'new_believer' AND cr.category = 'learn_about_christ')
                   OR
                   (p_request_type = 'prayer_guidance' AND cr.category = 'prayer_guidance')
               )
        ) THEN
            RETURN false;
        END IF;
    ELSIF p_request_type = 'counseling' THEN
        IF NOT EXISTS (
            SELECT 1
              FROM public.counseling_appointments AS ca
             WHERE ca.id = p_request_id
               AND ca.church_id = p_church_id
        ) THEN
            RETURN false;
        END IF;
    ELSE
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM public.church_request_assignments AS a
         WHERE a.church_id = p_church_id
           AND a.request_type = p_request_type
           AND a.request_id = p_request_id
           AND a.recipient_profile_id = auth.uid()
           AND a.assignment_status IN ('assigned', 'contacted')
    );
END;
$function$;

ALTER FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
-- The helper reveals only whether the current caller may view this exact assigned
-- request; the assignment RLS policy invokes it for the recipient's own rows.
GRANT EXECUTE ON FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    TO authenticated;

-- Re-open assignment metadata only while the authenticated recipient remains
-- an eligible, active Pastor/Deacon with a valid request assignment.
DROP POLICY IF EXISTS church_request_assignments_assigned_or_admin_read
    ON public.church_request_assignments;
CREATE POLICY church_request_assignments_assigned_or_admin_read
    ON public.church_request_assignments
    FOR SELECT TO authenticated
    USING (
        public.can_manage_church_content(church_id)
        OR (
            recipient_profile_id = (SELECT auth.uid())
            AND public.can_view_assigned_church_request(
                church_id, request_type, request_id
            )
        )
    );

-- Keep public leadership cards and request routes aligned when a profile
-- loses its Pastor/Deacon appointment, church membership or active status.
CREATE OR REPLACE FUNCTION public.sync_church_leadership_profile_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := COALESCE(auth.uid(), NEW.id);
BEGIN
    IF NEW.role IN ('pastor', 'deacon')
       AND NEW.church_id IS NOT NULL
       AND NEW.status = 'active'
       AND COALESCE(NEW.is_blocked, false) IS FALSE THEN
        DELETE FROM public.church_leaders
         WHERE profile_id = NEW.id
           AND church_id IS DISTINCT FROM NEW.church_id;

        UPDATE public.church_leaders AS l
           SET name = COALESCE(NULLIF(pg_catalog.btrim(NEW.full_name), ''), l.name),
               role = CASE NEW.role
                   WHEN 'pastor' THEN 'Pastor'
                   WHEN 'deacon' THEN 'Deacon'
               END
         WHERE l.profile_id = NEW.id
           AND l.church_id = NEW.church_id;
    ELSE
        DELETE FROM public.church_leaders
         WHERE profile_id = NEW.id;
    END IF;

    WITH revoked AS (
        UPDATE public.church_request_routes AS r
           SET is_active = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE r.recipient_profile_id = NEW.id
           AND r.is_active IS TRUE
           AND (
               r.church_id IS DISTINCT FROM NEW.church_id
               OR NEW.status IS DISTINCT FROM 'active'
               OR COALESCE(NEW.is_blocked, false) IS TRUE
               OR (r.request_type = 'counseling' AND NEW.role IS DISTINCT FROM 'pastor')
               OR (r.request_type <> 'counseling' AND NEW.role NOT IN ('pastor', 'deacon'))
           )
        RETURNING r.church_id, r.request_type, r.recipient_profile_id
    )
    INSERT INTO public.church_request_route_audit (
        church_id, request_type, recipient_profile_id, action, actor_id
    )
    SELECT
        revoked.church_id,
        revoked.request_type,
        revoked.recipient_profile_id,
        'removed',
        v_actor_id
    FROM revoked;

    UPDATE public.church_request_assignments AS a
       SET assignment_status = 'closed'
     WHERE a.recipient_profile_id = NEW.id
       AND a.assignment_status IN ('assigned', 'contacted')
       AND (
           a.church_id IS DISTINCT FROM NEW.church_id
           OR NEW.status IS DISTINCT FROM 'active'
           OR COALESCE(NEW.is_blocked, false) IS TRUE
           OR (a.request_type = 'counseling' AND NEW.role IS DISTINCT FROM 'pastor')
           OR (a.request_type <> 'counseling' AND NEW.role NOT IN ('pastor', 'deacon'))
       );

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.sync_church_leadership_profile_eligibility() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_church_leadership_profile_eligibility()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS church_leadership_profile_eligibility_sync
    ON public.profiles;
CREATE TRIGGER church_leadership_profile_eligibility_sync
    AFTER UPDATE OF role, church_id, status, is_blocked, full_name
    ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.sync_church_leadership_profile_eligibility();

-- -------------------------------------------------------------------------
-- 5. Route configuration RPCs. The active Church Admin of the approved
-- church controls Pastor/Deacon routes. Only Pastors may receive counseling.
-- An empty recipient array means Admin fallback for that category.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_church_request_route_roster()
RETURNS TABLE (
    profile_id uuid,
    full_name text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid := public.current_user_church_id();
BEGIN
    IF v_church_id IS NULL
       OR NOT public.can_manage_church_content(v_church_id) THEN
        RAISE EXCEPTION 'Only the Church Admin may manage leadership routing.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name::text, p.role::text
      FROM public.profiles AS p
     WHERE p.church_id = v_church_id
       AND p.role IN ('pastor', 'deacon')
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     ORDER BY
       CASE p.role WHEN 'pastor' THEN 1 ELSE 2 END,
       p.full_name NULLS LAST,
       p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_church_request_routes(p_church_id uuid)
RETURNS TABLE (
    request_type text,
    recipient_profile_id uuid,
    full_name text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Not authorized to view request routes for this church.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.request_type, r.recipient_profile_id,
           p.full_name::text, p.role::text
      FROM public.church_request_routes AS r
      JOIN public.profiles AS p
        ON p.id = r.recipient_profile_id
     WHERE r.church_id = p_church_id
       AND r.is_active IS TRUE
       AND p.church_id = p_church_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
       AND (
           (r.request_type = 'counseling' AND p.role = 'pastor')
           OR
           (r.request_type <> 'counseling' AND p.role IN ('pastor', 'deacon'))
       )
     ORDER BY r.request_type, p.full_name NULLS LAST;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_church_request_routes(
    p_church_id uuid,
    p_request_type text,
    p_recipient_profile_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_route_count integer := 0;
    v_allowed_roles text[];
BEGIN
    IF p_church_id IS NULL
       OR p_request_type IS NULL
       OR p_request_type NOT IN (
           'new_believer', 'prayer_guidance', 'prayer_request', 'counseling'
       ) THEN
        RAISE EXCEPTION 'A valid church and request category are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorized Church Admin may configure request routing.'
            USING ERRCODE = '42501';
    END IF;

    v_allowed_roles := CASE
        WHEN p_request_type = 'counseling' THEN ARRAY['pastor']::text[]
        ELSE ARRAY['pastor', 'deacon']::text[]
    END;

    IF COALESCE(pg_catalog.cardinality(p_recipient_profile_ids), 0) > 25 THEN
        RAISE EXCEPTION 'A request category may have at most 25 assigned leaders.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_recipient_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
         GROUP BY selected.profile_id
        HAVING pg_catalog.count(*) > 1
    ) THEN
        RAISE EXCEPTION 'A leader may be selected only once per category.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.unnest(COALESCE(p_recipient_profile_ids, ARRAY[]::uuid[])) AS selected(profile_id)
          LEFT JOIN public.profiles AS p
            ON p.id = selected.profile_id
           AND p.church_id = p_church_id
           AND p.role = ANY(v_allowed_roles)
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
         WHERE p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'Every recipient must be an active, unblocked eligible Pastor or Deacon in this church.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.church_request_route_audit (
        church_id, request_type, recipient_profile_id, action, actor_id
    )
    SELECT r.church_id, r.request_type, r.recipient_profile_id, 'removed', v_actor_id
      FROM public.church_request_routes AS r
     WHERE r.church_id = p_church_id
       AND r.request_type = p_request_type;

    -- Revoke outstanding assignments for recipients removed from this route.
    -- Completed/closed history is retained; retained recipients keep their
    -- existing assignments.
    UPDATE public.church_request_assignments AS a
       SET assignment_status = 'closed'
     WHERE a.church_id = p_church_id
       AND a.request_type = p_request_type
       AND a.assignment_status IN ('assigned', 'contacted')
       AND NOT (
           a.recipient_profile_id = ANY(
               COALESCE(p_recipient_profile_ids, ARRAY[]::uuid[])
           )
       );

    DELETE FROM public.church_request_routes
     WHERE church_id = p_church_id
       AND request_type = p_request_type;

    FOREACH v_profile_id IN ARRAY COALESCE(p_recipient_profile_ids, ARRAY[]::uuid[])
    LOOP
        INSERT INTO public.church_request_routes (
            church_id, request_type, recipient_profile_id, is_active, created_by
        )
        VALUES (
            p_church_id, p_request_type, v_profile_id, true, v_actor_id
        );

        INSERT INTO public.church_request_route_audit (
            church_id, request_type, recipient_profile_id, action, actor_id
        )
        VALUES (
            p_church_id, p_request_type, v_profile_id, 'assigned', v_actor_id
        );

        v_route_count := v_route_count + 1;
    END LOOP;

    RETURN v_route_count;
END;
$function$;

-- -------------------------------------------------------------------------
-- 6. Notifications for new assignments. Notification text intentionally
-- omits counseling/prayer content and contact details.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.notify_church_request_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_title text;
    v_message text;
BEGIN
    CASE NEW.request_type
        WHEN 'new_believer' THEN
            v_title := 'New believer connection request';
            v_message := 'A new believer connection request has been assigned to you.';
        WHEN 'prayer_guidance' THEN
            v_title := 'Prayer and spiritual guidance request';
            v_message := 'A prayer and spiritual guidance request has been assigned to you.';
        WHEN 'prayer_request' THEN
            v_title := 'New prayer request';
            v_message := 'A new church prayer request has been assigned to you.';
        WHEN 'counseling' THEN
            v_title := 'New counseling appointment';
            v_message := 'A confidential counseling appointment has been assigned to you.';
        ELSE
            v_title := 'New church leadership request';
            v_message := 'A church request has been assigned to you.';
    END CASE;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        NEW.recipient_profile_id,
        v_title,
        v_message,
        false,
        'leadership_request',
        NULL,
        NEW.church_id,
        '/leadership-inbox.html'
    );

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.notify_church_request_assignment() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.notify_church_request_assignment()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS church_request_assignment_notify
    ON public.church_request_assignments;
CREATE TRIGGER church_request_assignment_notify
    AFTER INSERT ON public.church_request_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.notify_church_request_assignment();

-- -------------------------------------------------------------------------
-- 7. Public and authenticated request routing. Each source row is assigned
-- only to configured same-church active accounts. Unrouted or membership
-- requests fall back to the existing Church Admin queue and notification.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.route_conversion_request_to_leaders()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_request_type text;
    v_count integer := 0;
BEGIN
    IF NEW.church_id IS NULL
       OR NOT public.is_approved_public_church(NEW.church_id) THEN
        RETURN NEW;
    END IF;

    v_request_type := CASE NEW.category
        WHEN 'learn_about_christ' THEN 'new_believer'
        WHEN 'prayer_guidance' THEN 'prayer_guidance'
        ELSE NULL
    END;

    IF v_request_type IS NOT NULL THEN
        INSERT INTO public.church_request_assignments (
            church_id, request_type, request_id, recipient_profile_id
        )
        SELECT
            NEW.church_id,
            v_request_type,
            NEW.id,
            r.recipient_profile_id
        FROM public.church_request_routes AS r
        JOIN public.profiles AS recipient
          ON recipient.id = r.recipient_profile_id
         AND recipient.church_id = NEW.church_id
         AND recipient.status = 'active'
         AND COALESCE(recipient.is_blocked, false) IS FALSE
        WHERE r.church_id = NEW.church_id
          AND r.request_type = v_request_type
          AND r.is_active IS TRUE
          AND recipient.role IN ('pastor', 'deacon')
        ON CONFLICT DO NOTHING;

        GET DIAGNOSTICS v_count = ROW_COUNT;
    END IF;

    -- Church Admins retain oversight and receive a notice whether or not
    -- the pastoral route has eligible recipients.
    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    SELECT
        admin_profile.id,
        'New church connection request',
        CASE WHEN v_count = 0
            THEN 'A new church connection or membership request is awaiting Admin review. No eligible pastoral recipient is configured.'
            ELSE 'A new church request has also been assigned to the appointed leadership team. It remains in the Admin oversight queue.'
        END,
        false,
        'church_request',
        NULL,
        NEW.church_id,
        '/admin.html'
    FROM public.profiles AS admin_profile
    WHERE admin_profile.church_id = NEW.church_id
      AND admin_profile.role = 'church_admin'
      AND admin_profile.status = 'active'
      AND COALESCE(admin_profile.is_blocked, false) IS FALSE;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.route_conversion_request_to_leaders() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.route_conversion_request_to_leaders()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS conversion_requests_route_to_leaders
    ON public.conversion_requests;
CREATE TRIGGER conversion_requests_route_to_leaders
    AFTER INSERT ON public.conversion_requests
    FOR EACH ROW
    EXECUTE FUNCTION public.route_conversion_request_to_leaders();

CREATE OR REPLACE FUNCTION public.route_prayer_request_to_leaders()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_count integer := 0;
BEGIN
    IF NEW.church_id IS NULL
       OR COALESCE(NEW.is_testimony, false) IS TRUE
       OR NOT public.is_approved_public_church(NEW.church_id) THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.church_request_assignments (
        church_id, request_type, request_id, recipient_profile_id
    )
    SELECT
        NEW.church_id,
        'prayer_request',
        NEW.id,
        r.recipient_profile_id
    FROM public.church_request_routes AS r
    JOIN public.profiles AS recipient
      ON recipient.id = r.recipient_profile_id
     AND recipient.church_id = NEW.church_id
     AND recipient.status = 'active'
     AND COALESCE(recipient.is_blocked, false) IS FALSE
    WHERE r.church_id = NEW.church_id
      AND r.request_type = 'prayer_request'
      AND r.is_active IS TRUE
      AND (
          recipient.role = 'pastor'
          OR (
              recipient.role = 'deacon'
              AND COALESCE(NEW.is_private, false) IS FALSE
          )
      )
    ON CONFLICT DO NOTHING;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    -- Church Admins retain oversight and receive a notice whether or not
    -- the pastoral route has eligible recipients.
    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    SELECT
        admin_profile.id,
        'New church prayer request',
        CASE WHEN v_count = 0
            THEN 'A new prayer request is awaiting Admin review. No eligible pastoral recipient is configured.'
            ELSE 'A new prayer request has also been assigned to the appointed leadership team. It remains in the Admin oversight queue.'
        END,
        false,
        'church_request',
        NEW.user_id,
        NEW.church_id,
        '/admin.html'
    FROM public.profiles AS admin_profile
    WHERE admin_profile.church_id = NEW.church_id
      AND admin_profile.role = 'church_admin'
      AND admin_profile.status = 'active'
      AND COALESCE(admin_profile.is_blocked, false) IS FALSE;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.route_prayer_request_to_leaders() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.route_prayer_request_to_leaders()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS prayer_requests_route_to_leaders
    ON public.prayer_requests;
CREATE TRIGGER prayer_requests_route_to_leaders
    AFTER INSERT ON public.prayer_requests
    FOR EACH ROW
    EXECUTE FUNCTION public.route_prayer_request_to_leaders();

CREATE OR REPLACE FUNCTION public.route_counseling_appointment_to_pastor()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.church_id IS NULL
       OR NOT public.is_approved_public_church(NEW.church_id) THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.church_request_assignments (
        church_id, request_type, request_id, recipient_profile_id
    )
    SELECT
        NEW.church_id,
        'counseling',
        NEW.id,
        r.recipient_profile_id
    FROM public.church_request_routes AS r
    JOIN public.profiles AS recipient
      ON recipient.id = r.recipient_profile_id
     AND recipient.church_id = NEW.church_id
     AND recipient.role = 'pastor'
     AND recipient.status = 'active'
     AND COALESCE(recipient.is_blocked, false) IS FALSE
    WHERE r.church_id = NEW.church_id
      AND r.request_type = 'counseling'
      AND r.is_active IS TRUE
    ON CONFLICT DO NOTHING;

    -- The existing submit_counseling_appointment RPC continues to notify
    -- active Church Admins as oversight/fallback. This trigger adds the
    -- configured Pastor recipient(s) without removing that Admin notice.
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.route_counseling_appointment_to_pastor() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.route_counseling_appointment_to_pastor()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS counseling_appointments_route_to_pastor
    ON public.counseling_appointments;
CREATE TRIGGER counseling_appointments_route_to_pastor
    AFTER INSERT ON public.counseling_appointments
    FOR EACH ROW
    EXECUTE FUNCTION public.route_counseling_appointment_to_pastor();

-- -------------------------------------------------------------------------
-- 8. Pastor/Deacon Leadership Inbox. SECURITY DEFINER avoids granting broad
-- source-table SELECT permissions. Every returned row must pass the narrow
-- assignment helper above.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_my_leadership_inbox(p_limit integer DEFAULT 50)
RETURNS TABLE (
    assignment_id uuid,
    request_type text,
    request_id uuid,
    church_id uuid,
    church_name text,
    requester_name text,
    contact_detail text,
    request_summary text,
    created_at timestamptz,
    request_status text,
    assignment_status text,
    is_private boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
    v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 100);
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.role
      INTO v_role
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF NOT FOUND OR v_role NOT IN ('pastor', 'deacon') THEN
        RAISE EXCEPTION 'An active Pastor or Deacon account is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH request_rows AS (
        SELECT
            a.id AS assignment_id,
            a.request_type,
            a.request_id,
            a.church_id,
            c.name::text AS church_name,
            COALESCE(NULLIF(cr.full_name, ''), 'Guest')::text AS requester_name,
            COALESCE(
                NULLIF(cr.contact_detail, ''),
                NULLIF(cr.phone_number, ''),
                NULLIF(cr.email, '')
            )::text AS contact_detail,
            COALESCE(
                NULLIF(cr.prayer_request, ''),
                NULLIF(cr.category, ''),
                'Church connection request'
            )::text AS request_summary,
            cr.created_at,
            COALESCE(cr.status, 'pending')::text AS request_status,
            a.assignment_status,
            false AS is_private
        FROM public.church_request_assignments AS a
        JOIN public.conversion_requests AS cr
          ON cr.id = a.request_id
         AND cr.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type IN ('new_believer', 'prayer_guidance')
          AND a.assignment_status IN ('assigned', 'contacted')
          AND public.can_view_assigned_church_request(
              a.church_id, a.request_type, a.request_id
          )

        UNION ALL

        SELECT
            a.id,
            a.request_type,
            a.request_id,
            a.church_id,
            c.name::text,
            COALESCE(
                NULLIF(pr.full_name, ''),
                NULLIF(pr.name, ''),
                'Guest'
            )::text,
            COALESCE(
                NULLIF(pr.contact_info, ''),
                NULLIF(pr.phone_number, ''),
                NULLIF(pr.phone, ''),
                NULLIF(pr.email, '')
            )::text,
            COALESCE(
                NULLIF(pr.prayer_request, ''),
                NULLIF(pr.request_text, ''),
                NULLIF(pr.content, ''),
                NULLIF(pr.message, ''),
                'Prayer request'
            )::text,
            pr.created_at,
            COALESCE(pr.status, 'pending')::text,
            a.assignment_status,
            COALESCE(pr.is_private, false)
        FROM public.church_request_assignments AS a
        JOIN public.prayer_requests AS pr
          ON pr.id = a.request_id
         AND pr.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'prayer_request'
          AND a.assignment_status IN ('assigned', 'contacted')
          AND public.can_view_assigned_church_request(
              a.church_id, a.request_type, a.request_id
          )

        UNION ALL

        SELECT
            a.id,
            a.request_type,
            a.request_id,
            a.church_id,
            c.name::text,
            ca.member_name::text,
            ca.member_email::text,
            ca.reason::text,
            ca.created_at,
            COALESCE(ca.status, 'Pending')::text,
            a.assignment_status,
            false
        FROM public.church_request_assignments AS a
        JOIN public.counseling_appointments AS ca
          ON ca.id = a.request_id
         AND ca.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'counseling'
          AND a.assignment_status IN ('assigned', 'contacted')
          AND ca.status = 'Pending'
          AND public.can_view_assigned_church_request(
              a.church_id, a.request_type, a.request_id
          )
    )
    SELECT
        rr.assignment_id,
        rr.request_type,
        rr.request_id,
        rr.church_id,
        rr.church_name,
        rr.requester_name,
        rr.contact_detail,
        rr.request_summary,
        rr.created_at,
        rr.request_status,
        rr.assignment_status,
        rr.is_private
    FROM request_rows AS rr
    ORDER BY rr.created_at DESC NULLS LAST
    LIMIT v_limit;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_my_leadership_request_status(
    p_assignment_id uuid,
    p_new_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_assignment public.church_request_assignments%ROWTYPE;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_assignment_id IS NULL
       OR p_new_status IS NULL
       OR p_new_status NOT IN ('contacted', 'closed') THEN
        RAISE EXCEPTION 'Choose Contacted or Closed for this assignment.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.*
      INTO v_assignment
      FROM public.church_request_assignments AS a
     WHERE a.id = p_assignment_id
       AND a.recipient_profile_id = auth.uid()
     FOR UPDATE;

    IF NOT FOUND
       OR NOT public.can_view_assigned_church_request(
           v_assignment.church_id,
           v_assignment.request_type,
           v_assignment.request_id
       ) THEN
        RAISE EXCEPTION 'You are not authorised to update this leadership assignment.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.church_request_assignments
       SET assignment_status = p_new_status
     WHERE id = p_assignment_id
       AND recipient_profile_id = auth.uid()
       AND assignment_status IN ('assigned', 'contacted');
END;
$function$;

-- -------------------------------------------------------------------------
-- 8A. Church Admin publication controls for the public leadership board.
-- A public card can only be created for an active, appointed Pastor/Deacon
-- profile in the same church. Display name and title are taken from profiles.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_church_leadership_board_roster(
    p_church_id uuid
)
RETURNS TABLE (
    profile_id uuid,
    full_name text,
    role text,
    is_listed boolean,
    bio text,
    image_url text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Only the Church Admin may manage this church leadership board.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        p.id,
        p.full_name::text,
        p.role::text,
        (l.id IS NOT NULL),
        l.bio,
        l.image_url
    FROM public.profiles AS p
    LEFT JOIN public.church_leaders AS l
      ON l.church_id = p_church_id
     AND l.profile_id = p.id
    WHERE p.church_id = p_church_id
      AND p.role IN ('pastor', 'deacon')
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) IS FALSE
    ORDER BY
        CASE p.role WHEN 'pastor' THEN 1 ELSE 2 END,
        p.full_name NULLS LAST,
        p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_church_leadership_board_listing(
    p_church_id uuid,
    p_profile_id uuid,
    p_is_published boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_full_name text;
    v_role text;
BEGIN
    IF p_church_id IS NULL
       OR p_profile_id IS NULL
       OR p_is_published IS NULL THEN
        RAISE EXCEPTION 'Church, appointed leader and publication choice are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Only the Church Admin may publish church leadership profiles.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        NULLIF(pg_catalog.btrim(p.full_name), ''),
        p.role
      INTO v_full_name, v_role
      FROM public.profiles AS p
     WHERE p.id = p_profile_id
       AND p.church_id = p_church_id
       AND p.role IN ('pastor', 'deacon')
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE
     FOR UPDATE;

    IF NOT FOUND OR v_full_name IS NULL THEN
        RAISE EXCEPTION 'Select an active, appointed Pastor or Deacon from this church.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_published IS TRUE THEN
        UPDATE public.church_leaders AS l
           SET name = v_full_name,
               role = CASE v_role
                   WHEN 'pastor' THEN 'Pastor'
                   WHEN 'deacon' THEN 'Deacon'
               END
         WHERE l.church_id = p_church_id
           AND l.profile_id = p_profile_id;

        IF NOT FOUND THEN
            INSERT INTO public.church_leaders (
                church_id, profile_id, name, role
            )
            VALUES (
                p_church_id,
                p_profile_id,
                v_full_name,
                CASE v_role
                    WHEN 'pastor' THEN 'Pastor'
                    WHEN 'deacon' THEN 'Deacon'
                END
            );
        END IF;
    ELSE
        DELETE FROM public.church_leaders
         WHERE church_id = p_church_id
           AND profile_id = p_profile_id;
    END IF;

    RETURN p_is_published;
END;
$function$;

-- -------------------------------------------------------------------------
-- 9. Assigned Pastors may approve or decline only counseling appointments
--    assigned to their own account. Church Admin/Super Admin oversight is
--    preserved through the existing church-content permission helper.
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.update_counseling_appointment_status(
    p_appointment_id uuid,
    p_new_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_member_user_id uuid;
    v_appointment_date date;
    v_current_status text;
    v_rows integer;
    v_is_church_admin boolean := false;
    v_is_assigned_pastor boolean := false;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_appointment_id IS NULL
       OR p_new_status IS NULL
       OR p_new_status NOT IN ('Approved', 'Declined') THEN
        RAISE EXCEPTION 'Invalid counseling status request.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.church_id, a.user_id, a.appointment_date, a.status
      INTO v_church_id, v_member_user_id, v_appointment_date, v_current_status
      FROM public.counseling_appointments AS a
     WHERE a.id = p_appointment_id
     FOR UPDATE;

    IF NOT FOUND OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'Counseling request not found or church scope is unavailable.'
            USING ERRCODE = 'P0002';
    END IF;

    v_is_church_admin := public.can_manage_church_content(v_church_id);
    v_is_assigned_pastor := public.can_view_assigned_church_request(
        v_church_id, 'counseling', p_appointment_id
    );

    IF NOT v_is_church_admin AND NOT v_is_assigned_pastor THEN
        RAISE EXCEPTION 'Only this church''s Church Admin or the Pastor assigned to this appointment may respond.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS member_profile
         WHERE member_profile.id = v_member_user_id
           AND member_profile.church_id = v_church_id
    ) THEN
        RAISE EXCEPTION 'The counseling requester no longer belongs to this church.'
            USING ERRCODE = '42501';
    END IF;

    IF v_current_status IS DISTINCT FROM 'Pending' THEN
        RAISE EXCEPTION 'Only pending counseling requests can be updated.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.counseling_appointments AS ca
       SET status = p_new_status
     WHERE ca.id = p_appointment_id
       AND ca.church_id = v_church_id
       AND ca.status = 'Pending';

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'Counseling request could not be updated.';
    END IF;

    -- The appointment has one final decision. Close every Pastor assignment
    -- so other assigned Pastors cannot act on a completed request.
    UPDATE public.church_request_assignments
       SET assignment_status = 'closed'
     WHERE church_id = v_church_id
       AND request_type = 'counseling'
       AND request_id = p_appointment_id
       AND assignment_status IN ('assigned', 'contacted');

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        v_member_user_id,
        'Counseling Request ' || p_new_status,
        'Your counseling appointment request for '
            || v_appointment_date::text
            || ' has been '
            || pg_catalog.lower(p_new_status)
            || '.',
        false,
        'counseling_status',
        v_actor_id,
        v_church_id,
        '/counseling.html'
    );

    RETURN pg_catalog.jsonb_build_object(
        'appointment_id', p_appointment_id,
        'status', p_new_status,
        'notification_created', true,
        'responded_by_assigned_pastor', v_is_assigned_pastor
    );
END;
$function$;

ALTER FUNCTION public.update_counseling_appointment_status(uuid, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_counseling_appointment_status(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_counseling_appointment_status(uuid, text)
    TO authenticated;

-- -------------------------------------------------------------------------
-- 10. Function ownership and execute grants.
-- -------------------------------------------------------------------------

ALTER FUNCTION public.get_church_request_route_roster() OWNER TO postgres;
ALTER FUNCTION public.get_church_request_routes(uuid) OWNER TO postgres;
ALTER FUNCTION public.set_church_request_routes(uuid, text, uuid[]) OWNER TO postgres;
ALTER FUNCTION public.get_my_leadership_inbox(integer) OWNER TO postgres;
ALTER FUNCTION public.update_my_leadership_request_status(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.get_church_leadership_board_roster(uuid) OWNER TO postgres;
ALTER FUNCTION public.set_church_leadership_board_listing(uuid, uuid, boolean) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_church_request_route_roster()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_church_request_routes(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_church_request_routes(uuid, text, uuid[])
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_leadership_inbox(integer)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_my_leadership_request_status(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_church_leadership_board_roster(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_church_leadership_board_listing(uuid, uuid, boolean)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_church_request_route_roster()
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_church_request_routes(uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_church_request_routes(uuid, text, uuid[])
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_leadership_inbox(integer)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_my_leadership_request_status(uuid, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_church_leadership_board_roster(uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_church_leadership_board_listing(uuid, uuid, boolean)
    TO authenticated;

COMMENT ON TABLE public.church_request_routes IS
    'Church Admin-managed Pastor/Deacon routing for public church connection, prayer, and counseling requests. No user role is inferred from public church_leaders cards.';
COMMENT ON TABLE public.church_request_assignments IS
    'Snapshot of the Pastor/Deacon recipients assigned when an individual church request was created.';
COMMENT ON TABLE public.church_request_route_audit IS
    'Audit history for Church Admin changes to Pastor/Deacon request routing.';
COMMENT ON FUNCTION public.get_my_leadership_inbox(integer) IS
    'Returns only request rows assigned to the active authenticated Pastor or Deacon in the same approved church.';
COMMENT ON FUNCTION public.update_my_leadership_request_status(uuid, text) IS
    'Allows a Pastor or Deacon to mark their own assigned request contacted or closed; does not grant Church Admin moderation rights.';
COMMENT ON COLUMN public.church_leaders.profile_id IS
    'Optional link to an actual appointed Pastor or Deacon profile. NULL preserves legacy public leadership cards that are not account assignments.';
COMMENT ON FUNCTION public.set_church_leadership_board_listing(uuid, uuid, boolean) IS
    'Allows the Church Admin to publish/unpublish a public leadership card only for an active appointed Pastor/Deacon in that same church.';

COMMIT;
