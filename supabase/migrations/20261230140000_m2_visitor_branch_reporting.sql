-- M2.4-G2 follow-up: branch-scoped Visitor aggregate reporting and export audit.
BEGIN;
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
              FROM public.profiles AS profile
              JOIN public.churches AS church ON church.id = p_church_id
             WHERE profile.id = auth.uid()
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
               AND profile.is_verified IS TRUE
               AND profile.role NOT IN ('super_admin', 'super-admin')
               AND NOT public.is_platform_admin(profile.id)
               AND church.status = 'approved'
               AND private.m2_finance_branch_member_is_active(profile.id, p_church_id)
               AND private.church_has_subscription_entitlement(
                    p_church_id, pg_catalog.statement_timestamp()
               )
               AND (
                    private.can_manage_church_visitors(p_church_id)
                    OR EXISTS (
                        SELECT 1
                          FROM private.church_visitor_assignments AS assignment
                          JOIN private.church_visitors AS visitor
                            ON visitor.id = assignment.visitor_id
                           AND visitor.church_id = assignment.church_id
                         WHERE assignment.church_id = p_church_id
                           AND assignment.assigned_profile_id = profile.id
                           AND assignment.status IN ('active', 'completed', 'declined')
                           AND visitor.consent_withdrawn_at IS NULL
                           AND visitor.retention_anonymized_at IS NULL
                    )
               )
       );
$function$;
ALTER FUNCTION private.can_view_my_visitor_followup_report(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_view_my_visitor_followup_report(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_visitor_followup_branch_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', organization.id,
                'organization_name', organization.name,
                'branch_id', church.id,
                'branch_name', church.name,
                'is_primary', organization.primary_church_id = church.id
            )
            ORDER BY (organization.primary_church_id = church.id) DESC,
                     church.name, church.id
        ),
        '[]'::jsonb
    )
    FROM public.profiles AS profile
    JOIN private.church_visitor_assignments AS assignment
      ON assignment.assigned_profile_id = profile.id
     AND assignment.status IN ('active', 'completed', 'declined')
    JOIN private.church_visitors AS visitor
      ON visitor.id = assignment.visitor_id
     AND visitor.church_id = assignment.church_id
     AND visitor.consent_withdrawn_at IS NULL
     AND visitor.retention_anonymized_at IS NULL
    JOIN public.churches AS church
      ON church.id = assignment.church_id
     AND church.status = 'approved'
    JOIN public.church_organization_branches AS organization_branch
      ON organization_branch.church_id = church.id
     AND organization_branch.branch_status = 'approved'
    JOIN public.church_organizations AS organization
      ON organization.id = organization_branch.organization_id
     AND organization.status = 'active'
    WHERE profile.id = auth.uid()
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) IS FALSE
      AND profile.is_verified IS TRUE
      AND profile.role NOT IN ('super_admin', 'super-admin')
      AND NOT public.is_platform_admin(profile.id)
      AND private.m2_finance_branch_member_is_active(profile.id, church.id)
      AND private.church_has_subscription_entitlement(
          church.id, pg_catalog.statement_timestamp()
      )
    GROUP BY profile.id;
$function$;
ALTER FUNCTION public.get_my_visitor_followup_branch_options() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_visitor_followup_branch_options()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_visitor_followup_branch_options()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_report(
    p_church_id uuid,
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
    v_as_of timestamptz := pg_catalog.statement_timestamp();
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL
       OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only an authorised Visitor Branch Admin may view this branch visitor report.'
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
             WHERE v.church_id = p_church_id
               AND v.created_at >= p_from AND v.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = p_church_id
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_visits x
              JOIN private.church_visitors v
                ON v.id = x.visitor_id AND v.church_id = x.church_id
             WHERE x.church_id = p_church_id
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
             WHERE x.church_id = p_church_id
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
             WHERE x.church_id = p_church_id
               AND x.visit_type = 'other'
               AND x.visited_at >= p_from AND x.visited_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = p_church_id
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
             WHERE a.church_id = p_church_id
               AND a.status = 'active'
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
              JOIN private.church_visitors v
                ON v.id = a.visitor_id AND v.church_id = a.church_id
             WHERE a.church_id = p_church_id
               AND a.status = 'active'
               AND a.due_at IS NOT NULL
               AND a.due_at < v_as_of
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = p_church_id
               AND a.status = 'completed'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_assignments a
             WHERE a.church_id = p_church_id
               AND a.status = 'declined'
               AND a.completed_at >= p_from AND a.completed_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitor_followup_log l
              JOIN private.church_visitors v
                ON v.id = l.visitor_id AND v.church_id = l.church_id
             WHERE l.church_id = p_church_id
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
             WHERE l.church_id = p_church_id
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
             WHERE l.church_id = p_church_id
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
             WHERE l.church_id = p_church_id
               AND l.action_type = 'meeting_scheduled'
               AND l.created_at >= p_from AND l.created_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = p_church_id
               AND v.linked_profile_id IS NOT NULL
               AND v.linked_at >= p_from AND v.linked_at < p_to
               AND v.consent_withdrawn_at IS NULL
               AND v.retention_anonymized_at IS NULL
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = p_church_id
               AND v.consent_withdrawn_at >= p_from
               AND v.consent_withdrawn_at < p_to
        ),
        (
            SELECT pg_catalog.count(*)
              FROM private.church_visitors v
             WHERE v.church_id = p_church_id
               AND v.retention_anonymized_at >= p_from
               AND v.retention_anonymized_at < p_to
        );
END;
$function$;
ALTER FUNCTION public.get_church_visitor_report(uuid,timestamptz,timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_report(uuid,timestamptz,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_report(uuid,timestamptz,timestamptz) TO authenticated;
COMMENT ON FUNCTION public.get_church_visitor_report(uuid,timestamptz,timestamptz) IS
'Returns aggregate Visitor CRM metrics for the explicitly selected branch after Visitor Branch Admin authorization.';
CREATE OR REPLACE FUNCTION public.get_my_visitor_followup_report(
    p_church_id uuid,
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
    v_church_id := p_church_id;
    IF v_actor IS NULL OR v_church_id IS NULL
       OR NOT private.can_view_my_visitor_followup_report(v_church_id) THEN
        RAISE EXCEPTION 'An active branch member with an eligible visitor assignment is required for this branch report.'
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
ALTER FUNCTION public.get_my_visitor_followup_report(uuid,timestamptz,timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_visitor_followup_report(uuid,timestamptz,timestamptz) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_my_visitor_followup_report(uuid,timestamptz,timestamptz) TO authenticated;
COMMENT ON FUNCTION public.get_my_visitor_followup_report(uuid,timestamptz,timestamptz) IS
'Returns the caller aggregate follow-up workload on an explicitly selected active branch.';
CREATE OR REPLACE FUNCTION public.record_visitor_report_export(
    p_church_id uuid,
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
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR NOT private.m2_finance_branch_member_is_active(v_actor, p_church_id) THEN
        RAISE EXCEPTION 'An active member of the selected branch is required to export its Visitor aggregates.'
            USING ERRCODE = '42501';
    END IF;

    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from
       OR p_to - p_from > INTERVAL '180 days'
       OR p_row_count IS NULL OR p_row_count NOT BETWEEN 0 AND 10000 THEN
        RAISE EXCEPTION 'Invalid visitor export period or row count.'
            USING ERRCODE = '22023';
    END IF;

    IF p_report_type = 'visitor_followup' THEN
        IF NOT private.can_manage_church_visitors(p_church_id) THEN
            RAISE EXCEPTION 'Only an authorised Visitor Branch Admin may export branch Visitor aggregates.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF p_report_type = 'my_visitor_followup' THEN
        IF NOT private.can_view_my_visitor_followup_report(p_church_id) THEN
            RAISE EXCEPTION 'Only an eligible assigned member may export this branch workload report.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        RAISE EXCEPTION 'Choose a supported Visitor report type.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.church_report_export_audit_log (
        church_id, actor_profile_id, report_type,
        period_start, period_end, row_count
    )
    VALUES (p_church_id, v_actor, p_report_type, p_from, p_to, p_row_count);
END;
$function$;
ALTER FUNCTION public.record_visitor_report_export(uuid,text,timestamptz,timestamptz,integer)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_visitor_report_export(uuid,text,timestamptz,timestamptz,integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_visitor_report_export(uuid,text,timestamptz,timestamptz,integer)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
