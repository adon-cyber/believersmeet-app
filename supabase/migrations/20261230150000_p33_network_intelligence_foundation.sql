-- P3.3-A: privacy-preserving organization-wide network intelligence.
-- Aggregates active membership, group participation and attendance without
-- returning branch identifiers, member identities, group names or roster rows.
-- Candidate only. Not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $p33_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.groups') IS NULL
       OR to_regclass('public.group_members') IS NULL
       OR to_regclass('private.church_attendance_sessions') IS NULL
       OR to_regclass('private.church_attendance_records') IS NULL THEN
        RAISE EXCEPTION 'P3.3 requires the M2 organization/branch foundation, Groups and private Attendance objects.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'organization_memberships'
           AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'branch_memberships'
           AND column_name = 'profile_is_blocked_snapshot'
    ) THEN
        RAISE EXCEPTION 'P3.3 requires M2.4 account-eligibility snapshots.';
    END IF;
END;
$p33_preflight$;

-- Centralized access check. Only an active Organization Owner, Administrator
-- or Auditor may view aggregated network intelligence. Finance Viewer and
-- branch roles do not receive organization-wide analytics access.
CREATE OR REPLACE FUNCTION private.can_view_organization_intelligence(
    p_organization_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_organization_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS actor
              JOIN public.organization_memberships AS membership
                ON membership.organization_id = p_organization_id
               AND membership.user_id = actor.id
              JOIN public.church_organizations AS organization
                ON organization.id = membership.organization_id
              JOIN public.organization_role_assignments AS role_assignment
                ON role_assignment.organization_id = membership.organization_id
               AND role_assignment.user_id = actor.id
             WHERE actor.id = auth.uid()
               AND actor.status = 'active'
               AND COALESCE(actor.is_blocked, false) IS FALSE
               AND organization.status = 'active'
               -- Organization-wide Network Intelligence is a multi-branch
               -- workspace. Single-branch churches retain their existing UI.
               AND (
                   SELECT pg_catalog.count(*)
                   FROM public.church_organization_branches AS approved_branch
                   WHERE approved_branch.organization_id = p_organization_id
                     AND approved_branch.branch_status = 'approved'
               ) >= 2
               AND membership.membership_status = 'active'
               AND membership.profile_status_snapshot = 'active'
               AND membership.profile_is_blocked_snapshot IS FALSE
               AND role_assignment.role_code IN ('owner', 'administrator', 'auditor')
               AND role_assignment.assignment_status = 'active'
               AND role_assignment.revoked_at IS NULL
       );
$function$;

REVOKE ALL ON FUNCTION private.can_view_organization_intelligence(uuid)
FROM PUBLIC, anon, authenticated, service_role;

-- This helper returns only currently eligible branch membership keys to the
-- parent definer functions. It is not granted to browser or service roles.
CREATE OR REPLACE FUNCTION private.organization_intelligence_eligible_branch_members(
    p_organization_id uuid
)
RETURNS TABLE (
    church_id uuid,
    user_id uuid,
    joined_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        branch_membership.church_id,
        branch_membership.user_id,
        organization_membership.joined_at
      FROM public.branch_memberships AS branch_membership
      JOIN public.church_organization_branches AS organization_branch
        ON organization_branch.organization_id = branch_membership.organization_id
       AND organization_branch.church_id = branch_membership.church_id
      JOIN public.churches AS church
        ON church.id = branch_membership.church_id
      JOIN public.organization_memberships AS organization_membership
        ON organization_membership.organization_id = branch_membership.organization_id
       AND organization_membership.user_id = branch_membership.user_id
      JOIN public.profiles AS profile
        ON profile.id = branch_membership.user_id
     WHERE branch_membership.organization_id = p_organization_id
       AND organization_branch.branch_status = 'approved'
       AND church.status = 'approved'
       AND branch_membership.membership_status = 'active'
       AND branch_membership.is_approved IS TRUE
       AND branch_membership.profile_status_snapshot = 'active'
       AND branch_membership.profile_is_blocked_snapshot IS FALSE
       AND organization_membership.membership_status = 'active'
       AND organization_membership.profile_status_snapshot = 'active'
       AND organization_membership.profile_is_blocked_snapshot IS FALSE
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE;
$function$;

REVOKE ALL ON FUNCTION private.organization_intelligence_eligible_branch_members(uuid)
FROM PUBLIC, anon, authenticated, service_role;

-- Return a fixed ten-person band instead of an exact member count. This
-- makes repeated report refreshes less useful for inferring single-person
-- changes while retaining a useful network-scale trend.
CREATE OR REPLACE FUNCTION private.organization_intelligence_cohort_band(
    p_count bigint
)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $function$
    SELECT CASE
        WHEN p_count IS NULL OR p_count < 10 THEN NULL
        ELSE
            (band.lower_bound::bigint)::text
            || '–' ||
            (band.lower_bound::bigint + 9)::text
    END
    FROM (
        SELECT pg_catalog.floor(p_count::numeric / 10) * 10 AS lower_bound
    ) AS band;
$function$;

REVOKE ALL ON FUNCTION private.organization_intelligence_cohort_band(bigint)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_my_organization_intelligence_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', organization.id,
                'organization_name', organization.name,
                'role_codes', (
                    SELECT COALESCE(
                        pg_catalog.jsonb_agg(role_assignment.role_code ORDER BY role_assignment.role_code),
                        '[]'::jsonb
                    )
                    FROM public.organization_role_assignments AS role_assignment
                    WHERE role_assignment.organization_id = organization.id
                      AND role_assignment.user_id = auth.uid()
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
    WHERE organization.status = 'active'
      AND private.can_view_organization_intelligence(organization.id);
$function$;

REVOKE ALL ON FUNCTION public.list_my_organization_intelligence_options()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_organization_intelligence_options()
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_organization_intelligence(
    p_organization_id uuid,
    p_months integer DEFAULT 6
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_minimum_cohort integer := 10;
    v_branch_count integer := 0;
    v_active_member_count bigint := 0;
    v_group_count bigint := 0;
    v_group_participant_count bigint := 0;
    v_attendance_participant_count bigint := 0;
    v_attendance_record_count bigint := 0;
    v_attended_mark_count bigint := 0;
    v_attendance_session_count bigint := 0;
    v_attendance_mark_share numeric;
    v_membership_trend jsonb := '[]'::jsonb;
    v_attendance_trend jsonb := '[]'::jsonb;
    v_period_start timestamptz := pg_catalog.statement_timestamp() - interval '90 days';
    v_month_start date;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view organization intelligence.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization to continue.'
            USING ERRCODE = '22023';
    END IF;

    IF p_months IS NULL OR p_months NOT BETWEEN 3 AND 12 THEN
        RAISE EXCEPTION 'Choose a trend period between 3 and 12 months.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.can_view_organization_intelligence(p_organization_id) THEN
        RAISE EXCEPTION 'You do not have permission to view this organization intelligence.'
            USING ERRCODE = '42501';
    END IF;

    v_month_start := (
        pg_catalog.date_trunc('month', pg_catalog.statement_timestamp())::date
        - ((p_months - 1) * interval '1 month')
    )::date;

    SELECT pg_catalog.count(*)::integer
      INTO v_branch_count
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church
        ON church.id = branch.church_id
     WHERE branch.organization_id = p_organization_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    SELECT pg_catalog.count(DISTINCT eligible_member.user_id)
      INTO v_active_member_count
      FROM private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_member;

    SELECT
        pg_catalog.count(DISTINCT ministry_group.id),
        pg_catalog.count(DISTINCT eligible_group_member.user_id)
      INTO v_group_count, v_group_participant_count
      FROM public.groups AS ministry_group
      JOIN public.church_organization_branches AS branch
        ON branch.organization_id = p_organization_id
       AND branch.church_id = ministry_group.church_id
       AND branch.branch_status = 'approved'
      JOIN public.churches AS church
        ON church.id = ministry_group.church_id
       AND church.status = 'approved'
      LEFT JOIN public.group_members AS group_member
        ON group_member.group_id = ministry_group.id
       AND group_member.status = 'approved'
      LEFT JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_group_member
        ON eligible_group_member.church_id = ministry_group.church_id
       AND eligible_group_member.user_id = group_member.user_id;

    -- The join above can include an approved group membership only when the
    -- person is also a currently eligible member of that exact branch.
    SELECT
        pg_catalog.count(DISTINCT attendance_record.profile_id)
            FILTER (WHERE attendance_record.attendance_status IN ('present', 'late')),
        pg_catalog.count(*),
        pg_catalog.count(*) FILTER (WHERE attendance_record.attendance_status IN ('present', 'late')),
        pg_catalog.count(DISTINCT attendance_session.id)
      INTO
        v_attendance_participant_count,
        v_attendance_record_count,
        v_attended_mark_count,
        v_attendance_session_count
      FROM private.church_attendance_sessions AS attendance_session
      JOIN private.church_attendance_records AS attendance_record
        ON attendance_record.session_id = attendance_session.id
       AND attendance_record.church_id = attendance_session.church_id
      JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_attendee
        ON eligible_attendee.church_id = attendance_session.church_id
       AND eligible_attendee.user_id = attendance_record.profile_id
      JOIN public.church_organization_branches AS branch
        ON branch.organization_id = p_organization_id
       AND branch.church_id = attendance_session.church_id
       AND branch.branch_status = 'approved'
     WHERE attendance_session.status = 'closed'
       AND attendance_session.starts_at >= v_period_start
       AND attendance_session.starts_at <= pg_catalog.statement_timestamp();

    IF v_attendance_record_count > 0
       AND v_attendance_participant_count >= v_minimum_cohort THEN
        v_attendance_mark_share := pg_catalog.round(
            ((v_attended_mark_count::numeric / v_attendance_record_count::numeric) * 100) / 5
        ) * 5;
    END IF;

    WITH month_series AS (
        SELECT (
            pg_catalog.date_trunc('month', pg_catalog.statement_timestamp())::date
            - (series.month_offset * interval '1 month')
        )::date AS month_start
        FROM pg_catalog.generate_series(0, p_months - 1) AS series(month_offset)
    ),
    monthly_members AS (
        SELECT
            pg_catalog.date_trunc('month', eligible_member.joined_at)::date AS month_start,
            pg_catalog.count(DISTINCT eligible_member.user_id)::integer AS member_count
          FROM private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_member
         WHERE eligible_member.joined_at IS NOT NULL
           AND eligible_member.joined_at >= v_month_start::timestamptz
           AND eligible_member.joined_at < (CURRENT_DATE + interval '1 day')::timestamptz
         GROUP BY pg_catalog.date_trunc('month', eligible_member.joined_at)::date
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'month', pg_catalog.to_char(month_series.month_start, 'YYYY-MM'),
                'new_members', CASE
                    WHEN COALESCE(monthly_members.member_count, 0) >= v_minimum_cohort
                    THEN private.organization_intelligence_cohort_band(monthly_members.member_count::bigint)
                    ELSE NULL
                END,
                'suppressed', COALESCE(monthly_members.member_count, 0) < v_minimum_cohort
            )
            ORDER BY month_series.month_start
        ),
        '[]'::jsonb
    )
      INTO v_membership_trend
      FROM month_series
      LEFT JOIN monthly_members
        ON monthly_members.month_start = month_series.month_start;

    WITH month_series AS (
        SELECT (
            pg_catalog.date_trunc('month', pg_catalog.statement_timestamp())::date
            - (series.month_offset * interval '1 month')
        )::date AS month_start
        FROM pg_catalog.generate_series(0, p_months - 1) AS series(month_offset)
    ),
    monthly_attendance AS (
        SELECT
            pg_catalog.date_trunc('month', attendance_session.starts_at)::date AS month_start,
            pg_catalog.count(DISTINCT attendance_record.profile_id)
                FILTER (WHERE attendance_record.attendance_status IN ('present', 'late'))::integer
                AS participant_count
          FROM private.church_attendance_sessions AS attendance_session
          JOIN private.church_attendance_records AS attendance_record
            ON attendance_record.session_id = attendance_session.id
           AND attendance_record.church_id = attendance_session.church_id
          JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_attendee
            ON eligible_attendee.church_id = attendance_session.church_id
           AND eligible_attendee.user_id = attendance_record.profile_id
          JOIN public.church_organization_branches AS branch
            ON branch.organization_id = p_organization_id
           AND branch.church_id = attendance_session.church_id
           AND branch.branch_status = 'approved'
         WHERE attendance_session.status = 'closed'
           AND attendance_session.starts_at >= v_month_start::timestamptz
           AND attendance_session.starts_at < (CURRENT_DATE + interval '1 day')::timestamptz
         GROUP BY pg_catalog.date_trunc('month', attendance_session.starts_at)::date
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'month', pg_catalog.to_char(month_series.month_start, 'YYYY-MM'),
                'participants', CASE
                    WHEN COALESCE(monthly_attendance.participant_count, 0) >= v_minimum_cohort
                    THEN private.organization_intelligence_cohort_band(monthly_attendance.participant_count::bigint)
                    ELSE NULL
                END,
                'suppressed', COALESCE(monthly_attendance.participant_count, 0) < v_minimum_cohort
            )
            ORDER BY month_series.month_start
        ),
        '[]'::jsonb
    )
      INTO v_attendance_trend
      FROM month_series
      LEFT JOIN monthly_attendance
        ON monthly_attendance.month_start = month_series.month_start;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', p_organization_id,
        'as_of', pg_catalog.statement_timestamp(),
        'privacy', pg_catalog.jsonb_build_object(
            'minimum_cohort_size', v_minimum_cohort,
            'suppression_enabled', true,
            'scope', 'organization_aggregate_only'
        ),
        'period', pg_catalog.jsonb_build_object(
            'attendance_days', 90,
            'trend_months', p_months,
            'attendance_from', v_period_start
        ),
        'overview', pg_catalog.jsonb_build_object(
            'approved_branches', v_branch_count,
            'active_members', CASE
                WHEN v_active_member_count >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_active_member_count)
                ELSE NULL
            END,
            'active_members_suppressed', v_active_member_count < v_minimum_cohort,
            'groups', CASE WHEN v_group_count >= 3 THEN v_group_count ELSE NULL END,
            'groups_suppressed', v_group_count < 3,
            'group_participants', CASE
                WHEN v_group_participant_count >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_group_participant_count)
                ELSE NULL
            END,
            'group_participants_suppressed', v_group_participant_count < v_minimum_cohort,
            'attendance_participants_90d', CASE
                WHEN v_attendance_participant_count >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_attendance_participant_count)
                ELSE NULL
            END,
            'attendance_participants_suppressed', v_attendance_participant_count < v_minimum_cohort,
            'attendance_sessions_90d', CASE
                WHEN v_attendance_participant_count >= v_minimum_cohort
                THEN v_attendance_session_count
                ELSE NULL
            END,
            'attendance_mark_share_percent', v_attendance_mark_share,
            'attendance_marks_suppressed', v_attendance_participant_count < v_minimum_cohort
        ),
        'membership_trend', v_membership_trend,
        'attendance_trend', v_attendance_trend
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_organization_intelligence(uuid, integer)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_organization_intelligence(uuid, integer)
TO authenticated;

COMMENT ON FUNCTION public.list_my_organization_intelligence_options() IS
'P3.3-A: returns active organizations where the signed-in, unblocked user has an active Owner, Administrator or Auditor assignment.';

COMMENT ON FUNCTION public.get_my_organization_intelligence(uuid, integer) IS
'P3.3-A: read-only organization-wide membership, group and attendance aggregates. It never returns branch identifiers, person identities, group names, rosters or finance data. Cells with fewer than 10 people are suppressed; displayed people counts use ten-person bands; attendance mark share is rounded to five percentage points; group totals below 3 groups are suppressed.';

COMMIT;
