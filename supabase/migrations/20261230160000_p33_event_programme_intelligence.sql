-- P3.3-B: organization-wide Event and Ministry Programme activity aggregates.
-- Uses only confirmed event registrations (free or paid/issued) and attending
-- programme RSVPs from currently eligible active members in approved branches.
-- Ticket values, payment rows, attendee identities, branch identities and
-- programme/event names are never returned.
-- Candidate only. Not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $p33b_preflight$
BEGIN
    IF to_regprocedure('private.can_view_organization_intelligence(uuid)') IS NULL
       OR to_regprocedure('private.organization_intelligence_eligible_branch_members(uuid)') IS NULL
       OR to_regprocedure('private.organization_intelligence_cohort_band(bigint)') IS NULL THEN
        RAISE EXCEPTION 'P3.3-B requires the P3.3-A privacy and authorization helpers.';
    END IF;

    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.programmes') IS NULL
       OR to_regclass('public.rsvps') IS NULL THEN
        RAISE EXCEPTION 'P3.3-B requires Events, confirmed event registration, ticket issuance, Programmes and RSVP sources.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='events'
           AND column_name IN ('id','church_id','event_date')
        GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 3
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='event_registrations'
           AND column_name IN ('event_id','profile_id','is_free','event_ticket_order_id')
        GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 4
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='event_ticket_orders'
           AND column_name IN ('id','event_id','payment_status','ticket_status','ticket_issued_at')
        GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 5
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='programmes'
           AND column_name IN ('id','church_id','programme_date','created_at')
        GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 4
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='rsvps'
           AND column_name IN ('programme_id','user_id','status')
        GROUP BY table_schema, table_name
        HAVING pg_catalog.count(*) = 3
    ) THEN
        RAISE EXCEPTION 'P3.3-B source columns do not match the verified Events and Programme schema.';
    END IF;
END;
$p33b_preflight$;

CREATE OR REPLACE FUNCTION public.get_my_organization_activity_intelligence(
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
    v_minimum_activity_count integer := 3;
    v_now timestamptz := pg_catalog.statement_timestamp();
    v_period_start date;
    v_events_past_90d bigint := 0;
    v_events_upcoming_90d bigint := 0;
    v_event_registrants_past_90d bigint := 0;
    v_event_registrants_upcoming_90d bigint := 0;
    v_upcoming_programme_count bigint := 0;
    v_programme_rsvp_people bigint := 0;
    v_event_trend jsonb := '[]'::jsonb;
    v_programme_trend jsonb := '[]'::jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view organization activity intelligence.'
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
        RAISE EXCEPTION 'You do not have permission to view this organization activity intelligence.'
            USING ERRCODE = '42501';
    END IF;

    v_period_start := (
        pg_catalog.date_trunc('month', v_now)::date
        - ((p_months - 1) * interval '1 month')
    )::date;

    -- Event volume is based on the event's owning branch, not its host or
    -- invited branches, so one shared event is counted once in its owner.
    SELECT
        pg_catalog.count(*) FILTER (
            WHERE event_row.event_date >= v_now - interval '90 days'
              AND event_row.event_date < v_now
        ),
        pg_catalog.count(*) FILTER (
            WHERE event_row.event_date >= v_now
              AND event_row.event_date < v_now + interval '90 days'
        )
      INTO v_events_past_90d, v_events_upcoming_90d
      FROM public.events AS event_row
      JOIN public.church_organization_branches AS organization_branch
        ON organization_branch.organization_id = p_organization_id
       AND organization_branch.church_id = event_row.church_id
       AND organization_branch.branch_status = 'approved'
      JOIN public.churches AS church
        ON church.id = event_row.church_id
       AND church.status = 'approved';

    -- Registrations are included only when free or when their paid ticket is
    -- authoritatively completed and issued. Pending/failed/refunded/reversed
    -- payments and revoked tickets never count. Guest rows are excluded because
    -- this measure is specifically active network-member participation.
    SELECT
        pg_catalog.count(DISTINCT registration.profile_id) FILTER (
            WHERE event_row.event_date >= v_now - interval '90 days'
              AND event_row.event_date < v_now
        ),
        pg_catalog.count(DISTINCT registration.profile_id) FILTER (
            WHERE event_row.event_date >= v_now
              AND event_row.event_date < v_now + interval '90 days'
        )
      INTO v_event_registrants_past_90d, v_event_registrants_upcoming_90d
      FROM public.events AS event_row
      JOIN public.church_organization_branches AS organization_branch
        ON organization_branch.organization_id = p_organization_id
       AND organization_branch.church_id = event_row.church_id
       AND organization_branch.branch_status = 'approved'
      JOIN public.churches AS church
        ON church.id = event_row.church_id
       AND church.status = 'approved'
      JOIN public.event_registrations AS registration
        ON registration.event_id = event_row.id
      JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_member
        ON eligible_member.church_id = event_row.church_id
       AND eligible_member.user_id = registration.profile_id
     WHERE (
            (
                registration.event_ticket_order_id IS NULL
                AND registration.is_free IS TRUE
            )
            OR EXISTS (
                SELECT 1
                  FROM public.event_ticket_orders AS ticket_order
                 WHERE ticket_order.id = registration.event_ticket_order_id
                   AND ticket_order.event_id = registration.event_id
                   AND ticket_order.payment_status = 'COMPLETED'
                   AND ticket_order.ticket_status = 'ISSUED'
                   AND ticket_order.ticket_issued_at IS NOT NULL
            )
       )
       AND event_row.event_date >= v_now - interval '90 days'
       AND event_row.event_date < v_now + interval '90 days';

    -- The programmes page supports dated and recurring/undated programmes.
    -- Only currently upcoming or undated recurring programmes are included.
    SELECT
        pg_catalog.count(DISTINCT ministry_programme.id)
      INTO v_upcoming_programme_count
      FROM public.programmes AS ministry_programme
      JOIN public.church_organization_branches AS organization_branch
        ON organization_branch.organization_id = p_organization_id
       AND organization_branch.church_id = ministry_programme.church_id
       AND organization_branch.branch_status = 'approved'
      JOIN public.churches AS church
        ON church.id = ministry_programme.church_id
       AND church.status = 'approved'
     WHERE ministry_programme.programme_date IS NULL
        OR ministry_programme.programme_date >= v_now;

    SELECT
        pg_catalog.count(DISTINCT rsvp.user_id)
      INTO v_programme_rsvp_people
      FROM public.programmes AS ministry_programme
      JOIN public.church_organization_branches AS organization_branch
        ON organization_branch.organization_id = p_organization_id
       AND organization_branch.church_id = ministry_programme.church_id
       AND organization_branch.branch_status = 'approved'
      JOIN public.churches AS church
        ON church.id = ministry_programme.church_id
       AND church.status = 'approved'
      JOIN public.rsvps AS rsvp
        ON rsvp.programme_id = ministry_programme.id
       AND rsvp.status = 'attending'
      JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_member
        ON eligible_member.church_id = ministry_programme.church_id
       AND eligible_member.user_id = rsvp.user_id
     WHERE ministry_programme.programme_date IS NULL
        OR ministry_programme.programme_date >= v_now;

    -- Monthly event series: event volume is shown only when at least three
    -- event records exist in the month; member registrants are ten-person bands.
    WITH month_series AS (
        SELECT (
            pg_catalog.date_trunc('month', v_now)::date
            - (series.month_offset * interval '1 month')
        )::date AS month_start
        FROM pg_catalog.generate_series(0, p_months - 1) AS series(month_offset)
    ),
    monthly_events AS (
        SELECT
            pg_catalog.date_trunc('month', event_row.event_date)::date AS month_start,
            pg_catalog.count(DISTINCT event_row.id)::integer AS event_count
          FROM public.events AS event_row
          JOIN public.church_organization_branches AS organization_branch
            ON organization_branch.organization_id = p_organization_id
           AND organization_branch.church_id = event_row.church_id
           AND organization_branch.branch_status = 'approved'
          JOIN public.churches AS church
            ON church.id = event_row.church_id
           AND church.status = 'approved'
         WHERE event_row.event_date >= v_period_start::timestamptz
           AND event_row.event_date < v_now
         GROUP BY pg_catalog.date_trunc('month', event_row.event_date)::date
    ),
    monthly_registrants AS (
        SELECT
            pg_catalog.date_trunc('month', event_row.event_date)::date AS month_start,
            pg_catalog.count(DISTINCT registration.profile_id)::bigint AS registrant_count
          FROM public.events AS event_row
          JOIN public.church_organization_branches AS organization_branch
            ON organization_branch.organization_id = p_organization_id
           AND organization_branch.church_id = event_row.church_id
           AND organization_branch.branch_status = 'approved'
          JOIN public.churches AS church
            ON church.id = event_row.church_id
           AND church.status = 'approved'
          JOIN public.event_registrations AS registration
            ON registration.event_id = event_row.id
          JOIN private.organization_intelligence_eligible_branch_members(p_organization_id) AS eligible_member
            ON eligible_member.church_id = event_row.church_id
           AND eligible_member.user_id = registration.profile_id
         WHERE event_row.event_date >= v_period_start::timestamptz
           AND event_row.event_date < v_now
           AND (
                (
                    registration.event_ticket_order_id IS NULL
                    AND registration.is_free IS TRUE
                )
                OR EXISTS (
                    SELECT 1
                      FROM public.event_ticket_orders AS ticket_order
                     WHERE ticket_order.id = registration.event_ticket_order_id
                       AND ticket_order.event_id = registration.event_id
                       AND ticket_order.payment_status = 'COMPLETED'
                       AND ticket_order.ticket_status = 'ISSUED'
                       AND ticket_order.ticket_issued_at IS NOT NULL
                )
           )
         GROUP BY pg_catalog.date_trunc('month', event_row.event_date)::date
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'month', pg_catalog.to_char(month_series.month_start, 'YYYY-MM'),
                'events_scheduled', CASE
                    WHEN COALESCE(monthly_events.event_count, 0) >= v_minimum_activity_count
                    THEN monthly_events.event_count
                    ELSE NULL
                END,
                'events_suppressed', COALESCE(monthly_events.event_count, 0) < v_minimum_activity_count,
                'member_registrants', CASE
                    WHEN COALESCE(monthly_registrants.registrant_count, 0) >= v_minimum_cohort
                    THEN private.organization_intelligence_cohort_band(monthly_registrants.registrant_count)
                    ELSE NULL
                END,
                'registrants_suppressed', COALESCE(monthly_registrants.registrant_count, 0) < v_minimum_cohort
            )
            ORDER BY month_series.month_start
        ),
        '[]'::jsonb
    )
      INTO v_event_trend
      FROM month_series
      LEFT JOIN monthly_events
        ON monthly_events.month_start = month_series.month_start
      LEFT JOIN monthly_registrants
        ON monthly_registrants.month_start = month_series.month_start;

    -- Programme trend uses programme publication timestamps. RSVP rows do not
    -- have a timestamp in the current schema, so we deliberately do not invent
    -- an RSVP trend from programme creation dates.
    WITH month_series AS (
        SELECT (
            pg_catalog.date_trunc('month', v_now)::date
            - (series.month_offset * interval '1 month')
        )::date AS month_start
        FROM pg_catalog.generate_series(0, p_months - 1) AS series(month_offset)
    ),
    monthly_programmes AS (
        SELECT
            pg_catalog.date_trunc('month', ministry_programme.created_at)::date AS month_start,
            pg_catalog.count(DISTINCT ministry_programme.id)::integer AS programme_count
          FROM public.programmes AS ministry_programme
          JOIN public.church_organization_branches AS organization_branch
            ON organization_branch.organization_id = p_organization_id
           AND organization_branch.church_id = ministry_programme.church_id
           AND organization_branch.branch_status = 'approved'
          JOIN public.churches AS church
            ON church.id = ministry_programme.church_id
           AND church.status = 'approved'
         WHERE ministry_programme.created_at >= v_period_start::timestamptz
           AND ministry_programme.created_at < v_now
         GROUP BY pg_catalog.date_trunc('month', ministry_programme.created_at)::date
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'month', pg_catalog.to_char(month_series.month_start, 'YYYY-MM'),
                'programmes_published', CASE
                    WHEN COALESCE(monthly_programmes.programme_count, 0) >= v_minimum_activity_count
                    THEN monthly_programmes.programme_count
                    ELSE NULL
                END,
                'suppressed', COALESCE(monthly_programmes.programme_count, 0) < v_minimum_activity_count
            )
            ORDER BY month_series.month_start
        ),
        '[]'::jsonb
    )
      INTO v_programme_trend
      FROM month_series
      LEFT JOIN monthly_programmes
        ON monthly_programmes.month_start = month_series.month_start;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', p_organization_id,
        'as_of', v_now,
        'privacy', pg_catalog.jsonb_build_object(
            'minimum_people_cohort', v_minimum_cohort,
            'minimum_activity_count', v_minimum_activity_count,
            'people_counts_bucketed', true,
            'scope', 'organization_aggregate_only'
        ),
        'period', pg_catalog.jsonb_build_object(
            'event_days', 90,
            'trend_months', p_months
        ),
        'events', pg_catalog.jsonb_build_object(
            'events_past_90d', CASE
                WHEN v_events_past_90d >= v_minimum_activity_count THEN v_events_past_90d
                ELSE NULL
            END,
            'events_past_90d_suppressed', v_events_past_90d < v_minimum_activity_count,
            'member_registrants_past_90d', CASE
                WHEN v_event_registrants_past_90d >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_event_registrants_past_90d)
                ELSE NULL
            END,
            'member_registrants_past_90d_suppressed', v_event_registrants_past_90d < v_minimum_cohort,
            'events_upcoming_90d', CASE
                WHEN v_events_upcoming_90d >= v_minimum_activity_count THEN v_events_upcoming_90d
                ELSE NULL
            END,
            'events_upcoming_90d_suppressed', v_events_upcoming_90d < v_minimum_activity_count,
            'member_registrants_upcoming_90d', CASE
                WHEN v_event_registrants_upcoming_90d >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_event_registrants_upcoming_90d)
                ELSE NULL
            END,
            'member_registrants_upcoming_90d_suppressed', v_event_registrants_upcoming_90d < v_minimum_cohort
        ),
        'programmes', pg_catalog.jsonb_build_object(
            'upcoming_programmes', CASE
                WHEN v_upcoming_programme_count >= v_minimum_activity_count
                THEN v_upcoming_programme_count
                ELSE NULL
            END,
            'upcoming_programmes_suppressed', v_upcoming_programme_count < v_minimum_activity_count,
            'programme_rsvp_participants', CASE
                WHEN v_programme_rsvp_people >= v_minimum_cohort
                THEN private.organization_intelligence_cohort_band(v_programme_rsvp_people)
                ELSE NULL
            END,
            'programme_rsvp_participants_suppressed', v_programme_rsvp_people < v_minimum_cohort
        ),
        'event_trend', v_event_trend,
        'programme_trend', v_programme_trend
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_organization_activity_intelligence(uuid, integer)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_organization_activity_intelligence(uuid, integer)
TO authenticated;

COMMENT ON FUNCTION public.get_my_organization_activity_intelligence(uuid, integer) IS
'P3.3-B: organization-wide Events and Ministry Programme activity aggregates. Counts only free or authoritatively paid-and-issued active-member registrations, and attending RSVPs from eligible members. Returns no person, branch, event, programme, payment-value or private-record details; people counts are ten-person bands and small activity counts are suppressed.';

COMMIT;
