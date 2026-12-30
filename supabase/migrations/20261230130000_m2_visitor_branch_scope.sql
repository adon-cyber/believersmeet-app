-- M2.4-G2: explicit branch-scoped Visitor CRM authorization.
-- Candidate only. Visitor contact data remains private and is never exposed
-- merely because a user holds an organization-wide role.
--
-- Branch Admins may administer the visitor register only for branches where
-- they have an active branch_admin role assignment. Assigned workers may see
-- only their own active assignments, and only while they remain active members
-- of the visitor-owning branch.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.church_organizations') IS NULL THEN
        RAISE EXCEPTION 'M2.4-G2 requires the M2.3 organization and branch membership foundations.';
    END IF;

    IF to_regprocedure('private.m2_finance_branch_member_is_active(uuid,uuid)') IS NULL
       OR to_regprocedure('private.m2_finance_user_has_branch_role(uuid,uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'M2.4-G2 requires the M2.4-E1 branch membership and role helpers.';
    END IF;

    IF to_regprocedure('private.can_manage_church_visitors(uuid)') IS NULL
       OR to_regprocedure('private.can_access_assigned_church_visitor(uuid)') IS NULL THEN
        RAISE EXCEPTION 'M2.4-G2 requires the P1 Visitor Management foundation.';
    END IF;
END;
$preflight$;

-- The visitor supervisor permission is deliberately narrower than an
-- organization role: it is the branch_admin role for this exact branch.
CREATE OR REPLACE FUNCTION private.can_manage_church_visitors(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND NOT public.is_platform_admin(auth.uid())
       AND private.m2_finance_user_has_branch_role(
            auth.uid(), p_church_id, 'branch_admin'
       )
       AND private.church_has_subscription_entitlement(
            p_church_id, pg_catalog.statement_timestamp()
       );
$function$;
ALTER FUNCTION private.can_manage_church_visitors(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_manage_church_visitors(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- An assigned worker must retain active, explicit membership in the visitor's
-- branch. A matching profiles.church_id alone is neither necessary nor enough.
CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor(p_visitor_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_visitor_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND NOT public.is_platform_admin(auth.uid())
       AND EXISTS (
            SELECT 1
              FROM private.church_visitors AS visitor
              JOIN public.churches AS church
                ON church.id = visitor.church_id
              JOIN private.church_visitor_assignments AS assignment
                ON assignment.church_id = visitor.church_id
               AND assignment.visitor_id = visitor.id
               AND assignment.assigned_profile_id = auth.uid()
               AND assignment.status = 'active'
              JOIN public.profiles AS profile
                ON profile.id = auth.uid()
             WHERE visitor.id = p_visitor_id
               AND visitor.consent_withdrawn_at IS NULL
               AND visitor.retention_anonymized_at IS NULL
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
               AND profile.is_verified IS TRUE
               AND profile.role NOT IN ('super_admin', 'super-admin')
               AND church.status = 'approved'
               AND private.m2_finance_branch_member_is_active(
                    auth.uid(), visitor.church_id
               )
               AND private.church_has_subscription_entitlement(
                    visitor.church_id, pg_catalog.statement_timestamp()
               )
       );
$function$;
ALTER FUNCTION private.can_access_assigned_church_visitor(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_assigned_church_visitor(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- Returns only branches where the caller has the exact Visitor CRM supervisor
-- role. This is intentionally narrower than the general active branch picker.
CREATE OR REPLACE FUNCTION public.get_my_visitor_admin_branch_options()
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
    JOIN public.branch_memberships AS membership
      ON membership.user_id = profile.id
     AND membership.membership_status = 'active'
     AND membership.profile_status_snapshot = 'active'
     AND membership.profile_is_blocked_snapshot IS FALSE
     AND membership.is_approved IS TRUE
    JOIN public.church_organization_branches AS organization_branch
      ON organization_branch.organization_id = membership.organization_id
     AND organization_branch.church_id = membership.church_id
     AND organization_branch.branch_status = 'approved'
    JOIN public.church_organizations AS organization
      ON organization.id = organization_branch.organization_id
     AND organization.status = 'active'
    JOIN public.churches AS church
      ON church.id = membership.church_id
     AND church.status = 'approved'
    WHERE profile.id = auth.uid()
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) IS FALSE
      AND private.can_manage_church_visitors(church.id);
$function$;
ALTER FUNCTION public.get_my_visitor_admin_branch_options() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_visitor_admin_branch_options()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_visitor_admin_branch_options()
    TO authenticated;

-- Branch-aware intake settings. The legacy no-argument overload remains
-- available for the original single-primary-branch experience.
CREATE OR REPLACE FUNCTION public.get_church_visitor_intake_settings(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_result jsonb;
    v_last_run timestamptz;
    v_ready boolean := false;
    v_schedule text := '15 23 * * *';
    v_timezone text := 'GMT';
BEGIN
    IF p_church_id IS NULL OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may view intake settings for this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT control.last_success_at, control.cron_expression, control.cron_timezone
      INTO v_last_run, v_schedule, v_timezone
      FROM private.church_visitor_retention_control AS control
     WHERE control.singleton_id IS TRUE;
    v_ready := v_last_run IS NOT NULL
        AND v_last_run >= pg_catalog.clock_timestamp() - INTERVAL '36 hours';

    SELECT pg_catalog.jsonb_build_object(
        'church_id', setting.church_id,
        'intake_enabled', setting.intake_enabled,
        'consent_version', setting.consent_version,
        'consent_text', setting.consent_text,
        'retention_days', setting.retention_days,
        'enabled_at', setting.enabled_at,
        'updated_at', setting.updated_at
    )
      INTO v_result
      FROM private.church_visitor_intake_settings AS setting
     WHERE setting.church_id = p_church_id;

    RETURN COALESCE(
        v_result,
        pg_catalog.jsonb_build_object(
            'church_id', p_church_id,
            'intake_enabled', false,
            'consent_version', NULL,
            'consent_text', NULL,
            'retention_days', NULL,
            'enabled_at', NULL,
            'updated_at', NULL
        )
    ) || pg_catalog.jsonb_build_object(
        'retention_job_last_run_at', v_last_run,
        'retention_job_ready', v_ready,
        'retention_schedule', v_schedule,
        'retention_timezone', v_timezone
    );
END;
$function$;
ALTER FUNCTION public.get_church_visitor_intake_settings(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_intake_settings(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_intake_settings(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.configure_church_visitor_intake(
    p_church_id uuid,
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
    v_last_run timestamptz;
    v_version text := NULLIF(pg_catalog.btrim(COALESCE(p_consent_version, '')), '');
    v_text text := NULLIF(pg_catalog.btrim(COALESCE(p_consent_text, '')), '');
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may configure intake for this branch.'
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
        SELECT control.last_success_at INTO v_last_run
          FROM private.church_visitor_retention_control AS control
         WHERE control.singleton_id IS TRUE;
        IF v_last_run IS NULL
           OR v_last_run < pg_catalog.clock_timestamp() - INTERVAL '36 hours' THEN
            RAISE EXCEPTION 'Visitor intake cannot be enabled because the automatic retention job is not healthy.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    INSERT INTO private.church_visitor_intake_settings (
        church_id, intake_enabled, consent_version, consent_text,
        retention_days, enabled_by, enabled_at, updated_by, updated_at
    )
    VALUES (
        p_church_id, p_intake_enabled, v_version, v_text,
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
        'church_id', p_church_id,
        'intake_enabled', p_intake_enabled,
        'consent_version', v_version,
        'retention_days', p_retention_days
    );
END;
$function$;
ALTER FUNCTION public.configure_church_visitor_intake(uuid, boolean, text, text, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.configure_church_visitor_intake(uuid, boolean, text, text, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.configure_church_visitor_intake(uuid, boolean, text, text, integer)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers(p_church_id uuid)
RETURNS TABLE (profile_id uuid, display_name text, role text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may view eligible follow-up workers.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT profile.id,
           COALESCE(NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    'Church member')::text,
           profile.role::text
      FROM public.profiles AS profile
     WHERE profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND profile.is_verified IS TRUE
       AND profile.role NOT IN ('super_admin', 'super-admin')
       AND NOT public.is_platform_admin(profile.id)
       AND private.m2_finance_branch_member_is_active(profile.id, p_church_id)
     ORDER BY COALESCE(NULLIF(pg_catalog.btrim(profile.display_name), ''),
                       NULLIF(pg_catalog.btrim(profile.full_name), ''),
                       'Church member'),
              profile.id;
END;
$function$;
ALTER FUNCTION public.get_church_visitor_followup_workers(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_followup_workers(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_followup_workers(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_linkable_members(p_church_id uuid)
RETURNS TABLE (profile_id uuid, display_name text, role text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may search for linkable members.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT profile.id,
           COALESCE(NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    'Church member')::text,
           profile.role::text
      FROM public.profiles AS profile
      JOIN auth.users AS auth_user ON auth_user.id = profile.id
     WHERE profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND profile.is_verified IS TRUE
       AND auth_user.email_confirmed_at IS NOT NULL
       AND profile.role NOT IN ('church_admin', 'super_admin', 'super-admin')
       AND NOT public.is_platform_admin(profile.id)
       AND private.m2_finance_branch_member_is_active(profile.id, p_church_id)
       AND NOT EXISTS (
            SELECT 1 FROM private.church_visitors AS visitor
             WHERE visitor.church_id = p_church_id
               AND visitor.linked_profile_id = profile.id
       )
     ORDER BY COALESCE(NULLIF(pg_catalog.btrim(profile.display_name), ''),
                       NULLIF(pg_catalog.btrim(profile.full_name), ''),
                       'Church member'),
              profile.id;
END;
$function$;
ALTER FUNCTION public.get_church_visitor_linkable_members(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_linkable_members(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_linkable_members(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitors(
    p_church_id uuid,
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
BEGIN
    IF p_church_id IS NULL OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may view this branch visitor register.'
            USING ERRCODE = '42501';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Choose a page size between 1 and 100 and a non-negative offset.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT visitor.id, visitor.display_name, visitor.email, visitor.phone,
           visitor.preferred_contact_method, visitor.capture_source, visitor.created_at,
           COALESCE(visit_summary.visit_count, 0)::bigint,
           visit_summary.last_visit_at,
           assignment.id, assignment.assigned_profile_id, assignment.status,
           assignment.due_at, visitor.linked_profile_id,
           CASE WHEN visitor.linked_profile_id IS NULL THEN NULL ELSE
                COALESCE(NULLIF(pg_catalog.btrim(linked_profile.display_name), ''),
                         NULLIF(pg_catalog.btrim(linked_profile.full_name), ''),
                         'Verified member') END::text
      FROM private.church_visitors AS visitor
      LEFT JOIN public.profiles AS linked_profile
        ON linked_profile.id = visitor.linked_profile_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.count(*) AS visit_count,
                 pg_catalog.max(visit.visited_at) AS last_visit_at
            FROM private.church_visitor_visits AS visit
           WHERE visit.visitor_id = visitor.id
      ) AS visit_summary ON true
      LEFT JOIN LATERAL (
          SELECT current_assignment.id,
                 current_assignment.assigned_profile_id,
                 current_assignment.status,
                 current_assignment.due_at
            FROM private.church_visitor_assignments AS current_assignment
           WHERE current_assignment.visitor_id = visitor.id
           ORDER BY CASE WHEN current_assignment.status = 'active' THEN 0 ELSE 1 END,
                    current_assignment.assigned_at DESC
           LIMIT 1
      ) AS assignment ON true
     WHERE visitor.church_id = p_church_id
       AND visitor.consent_withdrawn_at IS NULL
       AND visitor.retention_anonymized_at IS NULL
     ORDER BY visitor.created_at DESC, visitor.id
     LIMIT p_limit OFFSET p_offset;
END;
$function$;
ALTER FUNCTION public.get_church_visitors(uuid, integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitors(uuid, integer, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitors(uuid, integer, integer)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.create_church_visitor(
    p_church_id uuid,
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
    v_setting private.church_visitor_intake_settings%ROWTYPE;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_display_name, '')), '');
    v_email text := NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, ''))), '');
    v_phone text := NULLIF(pg_catalog.regexp_replace(COALESCE(p_phone, ''), '[[:space:]]+', '', 'g'), '');
    v_visitor_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR NOT private.can_manage_church_visitors(p_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may create a visitor record for this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT setting.* INTO v_setting
      FROM private.church_visitor_intake_settings AS setting
     WHERE setting.church_id = p_church_id;

    IF NOT FOUND OR v_setting.consent_version IS NULL
       OR v_setting.consent_text IS NULL OR v_setting.retention_days IS NULL THEN
        RAISE EXCEPTION 'Configure the visitor consent and retention settings for this branch first.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.church_visitor_retention_control AS control
         WHERE control.singleton_id IS TRUE
           AND control.last_success_at >= pg_catalog.clock_timestamp() - INTERVAL '36 hours'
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
            SELECT 1 FROM public.events AS event
             WHERE event.id = p_event_id
               AND (event.church_id = p_church_id OR event.host_church_id = p_church_id)
        )
    ) THEN
        RAISE EXCEPTION 'The selected event does not belong to this branch.'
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
        p_church_id, v_name, v_email, v_phone, p_preferred_contact_method,
        v_setting.consent_version, p_capture_source, p_event_id, v_actor
    )
    RETURNING id INTO v_visitor_id;

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        p_church_id, v_visitor_id, v_actor, 'staff_record_created',
        pg_catalog.jsonb_build_object('capture_source', p_capture_source)
    );
    RETURN v_visitor_id;
END;
$function$;
ALTER FUNCTION public.create_church_visitor(uuid, text, text, text, text, text, text, boolean, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_church_visitor(uuid, text, text, text, text, text, text, boolean, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_church_visitor(uuid, text, text, text, text, text, text, boolean, uuid)
    TO authenticated;

-- Existing visitor actions resolve the owning branch from the protected visitor
-- row, then pass that branch to the updated Visitor Branch Admin / assigned
-- worker helpers. A caller cannot substitute a branch ID.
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
    SELECT visitor.church_id INTO v_church_id
      FROM private.church_visitors AS visitor
     WHERE visitor.id = p_visitor_id
       AND visitor.consent_withdrawn_at IS NULL
       AND visitor.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may assign follow-up for this branch.'
            USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.profiles AS profile
         WHERE profile.id = p_assigned_profile_id
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND profile.is_verified IS TRUE
           AND profile.role NOT IN ('super_admin', 'super-admin')
           AND NOT public.is_platform_admin(profile.id)
           AND private.m2_finance_branch_member_is_active(profile.id, v_church_id)
    ) THEN
        RAISE EXCEPTION 'The follow-up worker must be an active, verified, unblocked member of this branch.'
            USING ERRCODE = '42501';
    END IF;
    IF p_due_at IS NOT NULL AND (
        p_due_at <= pg_catalog.clock_timestamp()
        OR p_due_at > pg_catalog.clock_timestamp() + INTERVAL '365 days'
    ) THEN
        RAISE EXCEPTION 'The follow-up date must be in the future and within 365 days.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.assigned_profile_id INTO v_previous_profile
      FROM private.church_visitor_assignments AS assignment
     WHERE assignment.visitor_id = p_visitor_id
       AND assignment.status = 'active'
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
        church_id, visitor_id, assignment_id, actor_profile_id, action_type
    )
    VALUES (
        v_church_id, p_visitor_id, v_assignment_id, v_actor,
        CASE WHEN v_previous_profile IS NULL THEN 'assigned' ELSE 'reassigned' END
    );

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
    v_existing_link uuid;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    SELECT visitor.church_id, visitor.linked_profile_id
      INTO v_church_id, v_existing_link
      FROM private.church_visitors AS visitor
     WHERE visitor.id = p_visitor_id
       AND visitor.consent_withdrawn_at IS NULL
       AND visitor.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only a Visitor Branch Admin may link a visitor to a member.'
            USING ERRCODE = '42501';
    END IF;
    IF v_reason IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 250 THEN
        RAISE EXCEPTION 'Record a short reason confirming how the person identity was verified.'
            USING ERRCODE = '22023';
    END IF;
    IF v_existing_link IS NOT NULL THEN
        IF v_existing_link = p_profile_id THEN RETURN true; END IF;
        RAISE EXCEPTION 'This visitor is already linked to a different member. A separate audited correction workflow is required; the original link cannot be overwritten.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN auth.users AS auth_user ON auth_user.id = profile.id
         WHERE profile.id = p_profile_id
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND profile.is_verified IS TRUE
           AND auth_user.email_confirmed_at IS NOT NULL
           AND profile.role NOT IN ('church_admin', 'super_admin', 'super-admin')
           AND NOT public.is_platform_admin(profile.id)
           AND private.m2_finance_branch_member_is_active(profile.id, v_church_id)
    ) THEN
        RAISE EXCEPTION 'The member must be active, verified, email-confirmed and an explicit member of this branch.'
            USING ERRCODE = '42501';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.church_visitors AS other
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

COMMENT ON FUNCTION public.get_my_visitor_admin_branch_options() IS
'Returns only the caller''s explicit active branches where they hold the branch_admin role required to administer the private Visitor CRM.';

COMMIT;
