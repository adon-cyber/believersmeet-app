-- P1-G: church-scoped and assignee-scoped aggregate visitor reporting.
-- Candidate source only. This migration is not applied to shared Staging or Production.
-- Aggregate RPCs intentionally return no visitor names, IDs, contact details or operational notes.

BEGIN;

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

COMMIT;
