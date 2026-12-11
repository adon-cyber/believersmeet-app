-- Preserve Leadership Inbox approvals and completed assignments.
-- The archive stores decision metadata only; confidential request text remains
-- in its source table and is returned only by the assignment-scoped inbox RPC.

BEGIN;

CREATE TABLE IF NOT EXISTS public.church_request_action_history (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    assignment_id uuid,
    request_type text NOT NULL
        CHECK (request_type IN (
            'new_believer', 'prayer_guidance', 'prayer_request', 'counseling'
        )),
    request_id uuid NOT NULL,
    recipient_profile_id uuid NOT NULL,
    actor_profile_id uuid,
    actor_role text,
    action_type text NOT NULL
        CHECK (action_type IN (
            'assigned',
            'marked_contacted',
            'assignment_archived',
            'assignment_removed',
            'approved',
            'declined',
            'request_status_changed',
            'legacy_state_imported'
        )),
    previous_assignment_status text,
    new_assignment_status text,
    previous_request_status text,
    new_request_status text,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb
        CHECK (pg_catalog.jsonb_typeof(metadata) = 'object')
);

COMMENT ON TABLE public.church_request_action_history IS
    'Append-only metadata history for Pastor/Deacon church request assignments and approval decisions. It deliberately excludes request body, prayer text, counseling reasons and contact details.';
COMMENT ON COLUMN public.church_request_action_history.metadata IS
    'Non-content event metadata only. Do not store prayer text, counseling details, requester contact data or other confidential request content here.';

CREATE INDEX IF NOT EXISTS church_request_action_history_assignment_idx
    ON public.church_request_action_history (assignment_id, occurred_at, id);

CREATE INDEX IF NOT EXISTS church_request_action_history_recipient_idx
    ON public.church_request_action_history (recipient_profile_id, occurred_at DESC);

CREATE INDEX IF NOT EXISTS church_request_action_history_church_request_idx
    ON public.church_request_action_history (church_id, request_type, request_id, occurred_at DESC);

ALTER TABLE public.church_request_action_history ENABLE ROW LEVEL SECURITY;

-- There is intentionally no direct PostgREST read/write grant. Leaders receive
-- their own history through get_my_leadership_inbox; history is immutable to
-- browser roles. Security-definer triggers append records.
REVOKE ALL ON TABLE public.church_request_action_history
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.audit_church_request_assignment_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_role text;
    v_assignment public.church_request_assignments%ROWTYPE;
    v_action_type text;
BEGIN
    IF v_actor_id IS NOT NULL THEN
        SELECT p.role
          INTO v_actor_role
          FROM public.profiles AS p
         WHERE p.id = v_actor_id;
    END IF;

    IF TG_OP = 'INSERT' THEN
        v_assignment := NEW;
        v_action_type := 'assigned';
        INSERT INTO public.church_request_action_history (
            church_id, assignment_id, request_type, request_id,
            recipient_profile_id, actor_profile_id, actor_role,
            action_type, new_assignment_status
        ) VALUES (
            v_assignment.church_id, v_assignment.id, v_assignment.request_type,
            v_assignment.request_id, v_assignment.recipient_profile_id,
            v_actor_id, v_actor_role, v_action_type, v_assignment.assignment_status
        );
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.assignment_status IS NOT DISTINCT FROM NEW.assignment_status THEN
            RETURN NEW;
        END IF;
        v_assignment := NEW;
        v_action_type := CASE NEW.assignment_status
            WHEN 'contacted' THEN 'marked_contacted'
            WHEN 'closed' THEN 'assignment_archived'
            ELSE 'request_status_changed'
        END;
        INSERT INTO public.church_request_action_history (
            church_id, assignment_id, request_type, request_id,
            recipient_profile_id, actor_profile_id, actor_role,
            action_type, previous_assignment_status, new_assignment_status
        ) VALUES (
            v_assignment.church_id, v_assignment.id, v_assignment.request_type,
            v_assignment.request_id, v_assignment.recipient_profile_id,
            v_actor_id, v_actor_role, v_action_type,
            OLD.assignment_status, NEW.assignment_status
        );
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        v_assignment := OLD;
        INSERT INTO public.church_request_action_history (
            church_id, assignment_id, request_type, request_id,
            recipient_profile_id, actor_profile_id, actor_role,
            action_type, previous_assignment_status
        ) VALUES (
            v_assignment.church_id, v_assignment.id, v_assignment.request_type,
            v_assignment.request_id, v_assignment.recipient_profile_id, v_actor_id, v_actor_role,
            'assignment_removed', v_assignment.assignment_status
        );
        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$function$;

ALTER FUNCTION public.audit_church_request_assignment_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.audit_church_request_assignment_change()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS church_request_assignment_history_insert
    ON public.church_request_assignments;
CREATE TRIGGER church_request_assignment_history_insert
    AFTER INSERT ON public.church_request_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_assignment_change();

DROP TRIGGER IF EXISTS church_request_assignment_history_update
    ON public.church_request_assignments;
CREATE TRIGGER church_request_assignment_history_update
    AFTER UPDATE OF assignment_status ON public.church_request_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_assignment_change();

DROP TRIGGER IF EXISTS church_request_assignment_history_delete
    ON public.church_request_assignments;
CREATE TRIGGER church_request_assignment_history_delete
    AFTER DELETE ON public.church_request_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_assignment_change();

-- Backfill current assignment snapshots created before this archive existed.
-- A legacy decision timestamp cannot be reconstructed; the import event makes
-- that limitation explicit instead of inventing an approval date.
INSERT INTO public.church_request_action_history (
    church_id, assignment_id, request_type, request_id, recipient_profile_id,
    actor_profile_id, actor_role, action_type, new_assignment_status,
    new_request_status, occurred_at, metadata
)
SELECT
    a.church_id,
    a.id,
    a.request_type,
    a.request_id,
    a.recipient_profile_id,
    NULL,
    NULL,
    'legacy_state_imported',
    a.assignment_status,
    CASE
        WHEN a.request_type IN ('new_believer', 'prayer_guidance')
            THEN (SELECT cr.status FROM public.conversion_requests cr WHERE cr.id=a.request_id AND cr.church_id=a.church_id)
        WHEN a.request_type='prayer_request'
            THEN (SELECT pr.status FROM public.prayer_requests pr WHERE pr.id=a.request_id AND pr.church_id=a.church_id)
        WHEN a.request_type='counseling'
            THEN (SELECT ca.status FROM public.counseling_appointments ca WHERE ca.id=a.request_id AND ca.church_id=a.church_id)
        ELSE NULL
    END,
    pg_catalog.clock_timestamp(),
    pg_catalog.jsonb_build_object(
        'record_origin', 'legacy_state_import',
        'original_assigned_at', a.assigned_at,
        'decision_timestamp_available', false
    )
FROM public.church_request_assignments AS a
WHERE NOT EXISTS (
    SELECT 1
      FROM public.church_request_action_history AS h
     WHERE h.assignment_id = a.id
);

CREATE OR REPLACE FUNCTION public.audit_church_request_source_status_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_role text;
    v_church_id uuid;
    v_request_id uuid;
    v_request_type text;
    v_old_status text;
    v_new_status text;
    v_action_type text;
    v_is_terminal boolean := false;
    v_assignment record;
BEGIN
    IF OLD.status IS NOT DISTINCT FROM NEW.status THEN
        RETURN NEW;
    END IF;

    v_church_id := NEW.church_id;
    v_request_id := NEW.id;
    v_old_status := OLD.status::text;
    v_new_status := NEW.status::text;

    IF TG_TABLE_NAME = 'conversion_requests' THEN
        v_request_type := CASE NEW.category
            WHEN 'learn_about_christ' THEN 'new_believer'
            WHEN 'prayer_guidance' THEN 'prayer_guidance'
            ELSE NULL
        END;
    ELSIF TG_TABLE_NAME = 'prayer_requests' THEN
        IF COALESCE(NEW.is_testimony, false) IS TRUE THEN
            RETURN NEW;
        END IF;
        v_request_type := 'prayer_request';
    ELSIF TG_TABLE_NAME = 'counseling_appointments' THEN
        v_request_type := 'counseling';
    ELSE
        RETURN NEW;
    END IF;

    IF v_church_id IS NULL OR v_request_type IS NULL THEN
        RETURN NEW;
    END IF;

    IF v_actor_id IS NOT NULL THEN
        SELECT p.role
          INTO v_actor_role
          FROM public.profiles AS p
         WHERE p.id = v_actor_id;
    END IF;

    v_action_type := CASE pg_catalog.lower(pg_catalog.btrim(COALESCE(v_new_status, '')))
        WHEN 'approved' THEN 'approved'
        WHEN 'approve' THEN 'approved'
        WHEN 'accepted' THEN 'approved'
        WHEN 'declined' THEN 'declined'
        WHEN 'rejected' THEN 'declined'
        WHEN 'denied' THEN 'declined'
        ELSE 'request_status_changed'
    END;

    v_is_terminal := pg_catalog.lower(pg_catalog.btrim(COALESCE(v_new_status, '')))
        IN ('approved', 'approve', 'accepted', 'declined', 'rejected', 'denied',
            'completed', 'complete', 'closed', 'cancelled', 'canceled', 'answered');

    FOR v_assignment IN
        SELECT a.id, a.recipient_profile_id, a.assignment_status
          FROM public.church_request_assignments AS a
         WHERE a.church_id = v_church_id
           AND a.request_type = v_request_type
           AND a.request_id = v_request_id
    LOOP
        INSERT INTO public.church_request_action_history (
            church_id, assignment_id, request_type, request_id,
            recipient_profile_id, actor_profile_id, actor_role,
            action_type, previous_assignment_status, new_assignment_status,
            previous_request_status, new_request_status
        ) VALUES (
            v_church_id, v_assignment.id, v_request_type, v_request_id,
            v_assignment.recipient_profile_id, v_actor_id, v_actor_role,
            v_action_type, v_assignment.assignment_status,
            CASE WHEN v_is_terminal THEN 'closed' ELSE v_assignment.assignment_status END,
            v_old_status, v_new_status
        );
    END LOOP;

    -- Once a request receives a terminal decision, archive all recipient
    -- assignments. Triggered assignment history records the archive transition.
    IF v_is_terminal THEN
        UPDATE public.church_request_assignments
           SET assignment_status = 'closed'
         WHERE church_id = v_church_id
           AND request_type = v_request_type
           AND request_id = v_request_id
           AND assignment_status IN ('assigned', 'contacted');
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.audit_church_request_source_status_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.audit_church_request_source_status_change()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS conversion_requests_leadership_history
    ON public.conversion_requests;
CREATE TRIGGER conversion_requests_leadership_history
    AFTER UPDATE OF status ON public.conversion_requests
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_source_status_change();

DROP TRIGGER IF EXISTS prayer_requests_leadership_history
    ON public.prayer_requests;
CREATE TRIGGER prayer_requests_leadership_history
    AFTER UPDATE OF status ON public.prayer_requests
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_source_status_change();

DROP TRIGGER IF EXISTS counseling_appointments_leadership_history
    ON public.counseling_appointments;
CREATE TRIGGER counseling_appointments_leadership_history
    AFTER UPDATE OF status ON public.counseling_appointments
    FOR EACH ROW
    EXECUTE FUNCTION public.audit_church_request_source_status_change();

-- Closed assignments remain visible only to the profile they were assigned
-- to, while the profile remains active and appointed in the same approved church.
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
           AND a.assignment_status IN ('assigned', 'contacted', 'closed')
    );
END;
$function$;

ALTER FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_assigned_church_request(uuid, text, uuid)
    TO authenticated;

DROP FUNCTION IF EXISTS public.get_my_leadership_inbox(integer);

CREATE OR REPLACE FUNCTION public.get_my_leadership_inbox(
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0,
    p_archive_filter text DEFAULT 'all'
)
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
    is_private boolean,
    assigned_at timestamptz,
    is_archived boolean,
    last_activity_at timestamptz,
    action_history jsonb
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
    v_offset integer := GREATEST(COALESCE(p_offset, 0), 0);
    v_filter text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_archive_filter, 'all')));
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF v_filter NOT IN ('all', 'open', 'archived') THEN
        RAISE EXCEPTION 'Choose All, Open or Archived for the inbox filter.'
            USING ERRCODE = '22023';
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
            false AS is_private,
            a.assigned_at
        FROM public.church_request_assignments AS a
        JOIN public.conversion_requests AS cr
          ON cr.id = a.request_id AND cr.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type IN ('new_believer', 'prayer_guidance')
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)

        UNION ALL

        SELECT
            a.id, a.request_type, a.request_id, a.church_id, c.name::text,
            COALESCE(NULLIF(pr.full_name, ''), NULLIF(pr.name, ''), 'Guest')::text,
            COALESCE(NULLIF(pr.contact_info, ''), NULLIF(pr.phone_number, ''),
                     NULLIF(pr.phone, ''), NULLIF(pr.email, ''))::text,
            COALESCE(NULLIF(pr.prayer_request, ''), NULLIF(pr.request_text, ''),
                     NULLIF(pr.content, ''), NULLIF(pr.message, ''), 'Prayer request')::text,
            pr.created_at,
            COALESCE(pr.status, 'pending')::text,
            a.assignment_status,
            COALESCE(pr.is_private, false),
            a.assigned_at
        FROM public.church_request_assignments AS a
        JOIN public.prayer_requests AS pr
          ON pr.id = a.request_id AND pr.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'prayer_request'
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)

        UNION ALL

        SELECT
            a.id, a.request_type, a.request_id, a.church_id, c.name::text,
            ca.member_name::text,
            ca.member_email::text,
            ca.reason::text,
            ca.created_at,
            COALESCE(ca.status, 'Pending')::text,
            a.assignment_status,
            false,
            a.assigned_at
        FROM public.church_request_assignments AS a
        JOIN public.counseling_appointments AS ca
          ON ca.id = a.request_id AND ca.church_id = a.church_id
        JOIN public.churches AS c ON c.id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'counseling'
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)
    ),
    classified_rows AS (
        SELECT
            rr.*,
            (
                rr.assignment_status = 'closed'
                OR pg_catalog.lower(pg_catalog.btrim(COALESCE(rr.request_status, '')))
                    IN ('approved', 'approve', 'accepted', 'declined', 'rejected', 'denied',
                        'completed', 'complete', 'closed', 'cancelled', 'canceled', 'answered')
            ) AS is_archived
        FROM request_rows AS rr
    ),
    filtered_rows AS (
        SELECT cr.*
        FROM classified_rows AS cr
        WHERE v_filter = 'all'
           OR (v_filter = 'open' AND cr.is_archived IS FALSE)
           OR (v_filter = 'archived' AND cr.is_archived IS TRUE)
    )
    SELECT
        fr.assignment_id,
        fr.request_type,
        fr.request_id,
        fr.church_id,
        fr.church_name,
        fr.requester_name,
        fr.contact_detail,
        fr.request_summary,
        fr.created_at,
        fr.request_status,
        fr.assignment_status,
        fr.is_private,
        fr.assigned_at,
        fr.is_archived,
        COALESCE(
            (SELECT pg_catalog.max(h.occurred_at)
               FROM public.church_request_action_history AS h
              WHERE h.assignment_id = fr.assignment_id
                AND h.recipient_profile_id = v_actor_id),
            fr.assigned_at
        ) AS last_activity_at,
        COALESCE(
            (SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'action_type', h.action_type,
                    'actor_role', h.actor_role,
                    'previous_assignment_status', h.previous_assignment_status,
                    'new_assignment_status', h.new_assignment_status,
                    'previous_request_status', h.previous_request_status,
                    'new_request_status', h.new_request_status,
                    'occurred_at', h.occurred_at
                ) ORDER BY h.occurred_at, h.id
            )
               FROM public.church_request_action_history AS h
              WHERE h.assignment_id = fr.assignment_id
                AND h.recipient_profile_id = v_actor_id),
            '[]'::jsonb
        ) AS action_history
    FROM filtered_rows AS fr
    ORDER BY fr.created_at DESC NULLS LAST, fr.assignment_id
    LIMIT v_limit
    OFFSET v_offset;
END;
$function$;

ALTER FUNCTION public.get_my_leadership_inbox(integer, integer, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_leadership_inbox(integer, integer, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_leadership_inbox(integer, integer, text)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_leadership_inbox_counts()
RETURNS TABLE (
    total_count bigint,
    open_count bigint,
    archived_count bigint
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
        SELECT a.assignment_status, COALESCE(cr.status, 'pending')::text AS request_status
        FROM public.church_request_assignments AS a
        JOIN public.conversion_requests AS cr ON cr.id = a.request_id AND cr.church_id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type IN ('new_believer', 'prayer_guidance')
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)

        UNION ALL

        SELECT a.assignment_status, COALESCE(pr.status, 'pending')::text
        FROM public.church_request_assignments AS a
        JOIN public.prayer_requests AS pr ON pr.id = a.request_id AND pr.church_id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'prayer_request'
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)

        UNION ALL

        SELECT a.assignment_status, COALESCE(ca.status, 'Pending')::text
        FROM public.church_request_assignments AS a
        JOIN public.counseling_appointments AS ca ON ca.id = a.request_id AND ca.church_id = a.church_id
        WHERE a.recipient_profile_id = v_actor_id
          AND a.request_type = 'counseling'
          AND public.can_view_assigned_church_request(a.church_id, a.request_type, a.request_id)
    ),
    classified_rows AS (
        SELECT
            (
                rr.assignment_status = 'closed'
                OR pg_catalog.lower(pg_catalog.btrim(COALESCE(rr.request_status, '')))
                    IN ('approved', 'approve', 'accepted', 'declined', 'rejected', 'denied',
                        'completed', 'complete', 'closed', 'cancelled', 'canceled', 'answered')
            ) AS is_archived
        FROM request_rows AS rr
    )
    SELECT
        pg_catalog.count(*)::bigint,
        pg_catalog.count(*) FILTER (WHERE is_archived IS FALSE)::bigint,
        pg_catalog.count(*) FILTER (WHERE is_archived IS TRUE)::bigint
    FROM classified_rows;
END;
$function$;

ALTER FUNCTION public.get_my_leadership_inbox_counts() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_leadership_inbox_counts()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_leadership_inbox_counts()
    TO authenticated;

-- A closed assignment can still be read by its original eligible recipient,
-- but the status update RPC below explicitly rejects attempts to change it.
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
    v_rows integer;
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
       OR v_assignment.assignment_status NOT IN ('assigned', 'contacted')
       OR NOT public.can_view_assigned_church_request(
           v_assignment.church_id,
           v_assignment.request_type,
           v_assignment.request_id
       ) THEN
        RAISE EXCEPTION 'You are not authorised to update this open leadership assignment.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.church_request_assignments
       SET assignment_status = p_new_status
     WHERE id = p_assignment_id
       AND recipient_profile_id = auth.uid()
       AND assignment_status IN ('assigned', 'contacted');

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'This leadership assignment is already archived or unavailable.'
            USING ERRCODE = '55000';
    END IF;
END;
$function$;

ALTER FUNCTION public.update_my_leadership_request_status(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_leadership_request_status(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_my_leadership_request_status(uuid, text)
    TO authenticated;

COMMENT ON FUNCTION public.get_my_leadership_inbox(integer, integer, text) IS
    'Paged Leadership Inbox for active Pastors/Deacons. Returns open, archived or all requests assigned to the caller, including immutable metadata-only action history.';
COMMENT ON FUNCTION public.get_my_leadership_inbox_counts() IS
    'Returns open, archived and total counts for the active Pastor/Deacon caller, scoped to the caller own assignments.';
COMMENT ON FUNCTION public.update_my_leadership_request_status(uuid, text) IS
    'Allows an active Pastor/Deacon to mark only an open assignment contacted or closed; every transition is archived by a database trigger.';

COMMIT;
