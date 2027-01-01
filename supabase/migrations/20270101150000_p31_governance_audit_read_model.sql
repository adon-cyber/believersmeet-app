-- P3.1-E: permission-filtered organization governance audit history.
-- Owners/Administrators may see the recorded reason. Auditors receive only
-- administrative event metadata and never the free-text reason.
-- Candidate only; apply after the M2 organization-registration and additional-branch migrations and P3.1-A/B audit structures.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

CREATE INDEX IF NOT EXISTS organization_audit_log_governance_history_idx
    ON private.organization_audit_log (organization_id, created_at DESC, id DESC)
    WHERE action LIKE 'organization_role_%'
       OR action = 'organization_owner_transferred'
       OR action LIKE 'branch_role_%'
       OR action LIKE 'organization_invitation_%'
       OR action LIKE 'branch_invitation_%';

CREATE OR REPLACE FUNCTION public.list_my_organization_audit_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'organization_id', organization.id,
                'organization_name', organization.name,
                'organization_status', organization.status,
                'role_codes', (
                    SELECT COALESCE(
                        jsonb_agg(role_assignment.role_code ORDER BY role_assignment.role_code),
                        '[]'::jsonb
                    )
                    FROM public.organization_role_assignments AS role_assignment
                    WHERE role_assignment.organization_id = organization.id
                      AND role_assignment.user_id = actor.id
                      AND role_assignment.role_code IN ('owner', 'administrator', 'auditor')
                      AND role_assignment.assignment_status = 'active'
                      AND role_assignment.revoked_at IS NULL
                )
            )
            ORDER BY organization.name, organization.id
        ),
        '[]'::jsonb
    )
    FROM public.church_organizations AS organization
    JOIN public.organization_memberships AS membership
      ON membership.organization_id = organization.id
    JOIN public.profiles AS actor
      ON actor.id = membership.user_id
    WHERE actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) IS FALSE
      AND membership.membership_status = 'active'
      AND membership.profile_status_snapshot = 'active'
      AND membership.profile_is_blocked_snapshot IS FALSE
      -- Multi-branch organizations and approved parent-organization applicants
      -- may open governance history; independent single-branch churches retain
      -- their existing church-admin experience.
      AND (
          (
              SELECT pg_catalog.count(*)
              FROM public.church_organization_branches AS approved_branch
              WHERE approved_branch.organization_id = organization.id
                AND approved_branch.branch_status = 'approved'
          ) >= 2
          OR EXISTS (
              SELECT 1
              FROM private.organization_registration_applications AS parent_application
              WHERE parent_application.organization_id = organization.id
                AND parent_application.application_status = 'approved'
          )
      )
      AND EXISTS (
          SELECT 1
          FROM public.organization_role_assignments AS eligible_role
          WHERE eligible_role.organization_id = organization.id
            AND eligible_role.user_id = actor.id
            AND eligible_role.role_code IN ('owner', 'administrator', 'auditor')
            AND eligible_role.assignment_status = 'active'
            AND eligible_role.revoked_at IS NULL
      );
$function$;

CREATE OR REPLACE FUNCTION public.get_my_organization_governance_audit(
    p_organization_id uuid,
    p_before timestamptz DEFAULT NULL,
    p_before_id uuid DEFAULT NULL,
    p_limit integer DEFAULT 25
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_is_authorized boolean := false;
    v_can_read_reason boolean := false;
    v_has_more boolean := false;
    v_items jsonb := '[]'::jsonb;
    v_next_cursor jsonb := NULL;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view governance history.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization to continue.'
            USING ERRCODE = '22023';
    END IF;

    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 THEN
        RAISE EXCEPTION 'Choose a history page size between 1 and 100.'
            USING ERRCODE = '22023';
    END IF;

    IF (p_before IS NULL) <> (p_before_id IS NULL) THEN
        RAISE EXCEPTION 'The governance history cursor is invalid.'
            USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS actor
        JOIN public.organization_memberships AS membership
          ON membership.user_id = actor.id
         AND membership.organization_id = p_organization_id
        JOIN public.organization_role_assignments AS role_assignment
          ON role_assignment.user_id = actor.id
         AND role_assignment.organization_id = p_organization_id
        WHERE actor.id = v_actor_id
          AND actor.status = 'active'
          AND COALESCE(actor.is_blocked, false) IS FALSE
          AND membership.membership_status = 'active'
          AND membership.profile_status_snapshot = 'active'
          AND membership.profile_is_blocked_snapshot IS FALSE
          AND role_assignment.role_code IN ('owner', 'administrator', 'auditor')
          AND role_assignment.assignment_status = 'active'
          AND role_assignment.revoked_at IS NULL
    )
      INTO v_is_authorized;

    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS actor
        JOIN public.organization_memberships AS membership
          ON membership.user_id = actor.id
         AND membership.organization_id = p_organization_id
        JOIN public.organization_role_assignments AS role_assignment
          ON role_assignment.user_id = actor.id
         AND role_assignment.organization_id = p_organization_id
        WHERE actor.id = v_actor_id
          AND actor.status = 'active'
          AND COALESCE(actor.is_blocked, false) IS FALSE
          AND membership.membership_status = 'active'
          AND membership.profile_status_snapshot = 'active'
          AND membership.profile_is_blocked_snapshot IS FALSE
          AND role_assignment.role_code IN ('owner', 'administrator')
          AND role_assignment.assignment_status = 'active'
          AND role_assignment.revoked_at IS NULL
    )
      INTO v_can_read_reason;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'You do not have permission to view this organization governance history.'
            USING ERRCODE = '42501';
    END IF;

    WITH selected_events AS (
        SELECT
            audit.id,
            audit.action,
            audit.branch_church_id,
            audit.actor_user_id,
            audit.target_user_id,
            audit.details,
            audit.created_at,
            COALESCE(
                NULLIF(pg_catalog.btrim(actor_profile.display_name), ''),
                NULLIF(pg_catalog.btrim(actor_profile.full_name), ''),
                NULLIF(pg_catalog.btrim(actor_profile.username), ''),
                'Former or unavailable account'
            ) AS actor_name,
            COALESCE(
                NULLIF(pg_catalog.btrim(target_profile.display_name), ''),
                NULLIF(pg_catalog.btrim(target_profile.full_name), ''),
                NULLIF(pg_catalog.btrim(target_profile.username), ''),
                CASE WHEN audit.target_user_id IS NULL THEN NULL ELSE 'Former or unavailable account' END
            ) AS target_name,
            branch_church.name AS branch_name,
            pg_catalog.row_number() OVER (ORDER BY audit.created_at DESC, audit.id DESC) AS row_number
        FROM private.organization_audit_log AS audit
        LEFT JOIN public.profiles AS actor_profile
          ON actor_profile.id = audit.actor_user_id
        LEFT JOIN public.profiles AS target_profile
          ON target_profile.id = audit.target_user_id
        LEFT JOIN public.church_organization_branches AS organization_branch
          ON organization_branch.organization_id = audit.organization_id
         AND organization_branch.church_id = audit.branch_church_id
        LEFT JOIN public.churches AS branch_church
          ON branch_church.id = organization_branch.church_id
        WHERE audit.organization_id = p_organization_id
          AND (
              audit.action LIKE 'organization_role_%'
              OR audit.action = 'organization_owner_transferred'
              OR audit.action LIKE 'branch_role_%'
              OR audit.action LIKE 'organization_invitation_%'
              OR audit.action LIKE 'branch_invitation_%'
          )
          AND (
              p_before IS NULL
              OR (audit.created_at, audit.id) < (p_before, p_before_id)
          )
        ORDER BY audit.created_at DESC, audit.id DESC
        LIMIT (p_limit + 1)
    ),
    page_events AS (
        SELECT *
        FROM selected_events
        WHERE row_number <= p_limit
    ),
    page_meta AS (
        SELECT
            EXISTS (
                SELECT 1 FROM selected_events WHERE row_number > p_limit
            ) AS has_more,
            (
                SELECT jsonb_build_object(
                    'created_at', last_event.created_at,
                    'id', last_event.id
                )
                FROM page_events AS last_event
                ORDER BY last_event.row_number DESC
                LIMIT 1
            ) AS last_cursor
    )
    SELECT
        COALESCE(
            jsonb_agg(
                jsonb_build_object(
                    'event_id', page_event.id,
                    'action', page_event.action,
                    'actor_name', page_event.actor_name,
                    'target_name', page_event.target_name,
                    'branch_church_id', page_event.branch_church_id,
                    'branch_name', page_event.branch_name,
                    'role_code', CASE
                        WHEN page_event.details->>'role_code' IN (
                            'owner', 'administrator', 'auditor', 'finance_viewer',
                            'branch_admin', 'pastor', 'deacon', 'group_leader', 'event_manager'
                        ) THEN page_event.details->>'role_code'
                        ELSE NULL
                    END,
                    'reason', CASE
                        WHEN v_can_read_reason
                         AND pg_catalog.char_length(COALESCE(page_event.details->>'reason', '')) <= 500
                        THEN NULLIF(page_event.details->>'reason', '')
                        ELSE NULL
                    END,
                    'occurred_at', page_event.created_at
                )
                ORDER BY page_event.row_number
            ) FILTER (WHERE page_event.id IS NOT NULL),
            '[]'::jsonb
        ),
        COALESCE(page_meta.has_more, false),
        CASE WHEN page_meta.has_more THEN page_meta.last_cursor ELSE NULL END
      INTO v_items, v_has_more, v_next_cursor
      FROM page_meta
      LEFT JOIN page_events AS page_event ON true
     GROUP BY page_meta.has_more, page_meta.last_cursor;

    RETURN jsonb_build_object(
        'items', v_items,
        'has_more', v_has_more,
        'next_cursor', v_next_cursor,
        'can_view_reasons', v_can_read_reason
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.list_my_organization_audit_options()
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_organization_audit_options()
    TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_organization_governance_audit(uuid, timestamptz, uuid, integer)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_organization_governance_audit(uuid, timestamptz, uuid, integer)
    TO authenticated;

COMMENT ON FUNCTION public.list_my_organization_audit_options() IS
    'P3.1-E returns only organizations where the caller has an active eligible Owner, Administrator or Auditor role. It contains no membership directory.';
COMMENT ON FUNCTION public.get_my_organization_governance_audit(uuid, timestamptz, uuid, integer) IS
    'P3.1-E permission-filtered governance history. Owner/Administrator can view recorded reasons; Auditor sees only administrative metadata. No raw audit details, financial transactions, donor data or confidential ministry records are exposed.';

COMMIT;
