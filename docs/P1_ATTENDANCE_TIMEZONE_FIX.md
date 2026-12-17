# P1-D — Attendance schedule-local generation window

**Status:** Candidate forward-only migration and tests are committed on the branch. Static checks and isolated PostgreSQL 17 runtime validation passed in GitHub Actions run #58; not applied to shared Staging or Production.
**Date:** 17 December 2026 (Africa/Kampala)  
**Target:** work/p1-visitor-attendance-20261216 / PR #47  
**Environment:** BelieversMeet-Staging was inspected read-only. No schema, function, data, migration-ledger, setting or Production resource was changed.

## Local implementation checkpoint — 16 December 2026

The Supabase CLI generated the forward-only migration:

`supabase/migrations/20261216195226_fix_attendance_schedule_local_date_window.sql`

Added regression files:

- `tests/attendance-schedule-timezone.static.test.cjs`
- `tests/attendance-schedule-timezone.runtime.sql`

The timezone static regression file passed 4/4 tests. The complete local repository Node test suite passed 372/372 tests on the P1 worktree. The existing Church Admin OTP static assertion remains independent of Windows/Linux line endings; the registration implementation itself was not changed.

The runtime fixture uses a disposable PostgreSQL 17 database and checks schedule-local dates in both timezone directions, idempotency, recurrence/window bounds, DST conversions, and preservation of function owner, SECURITY DEFINER, empty search_path and ACL. GitHub Actions run #58 completed successfully on commit `ad9d591e9c2199e4e6bbb138c9c2cf2f4fe612c3`; the attendance timezone static check and isolated PostgreSQL 17 runtime step both passed.

The candidate migration has not been applied to BelieversMeet-Staging or Production. Run #58 validates the fixture in a disposable CI database; it is not a deployment or live-database mutation.

## Confirmed live defect

The live Staging function is:

~~~sql
private.generate_attendance_sessions(p_schedule_id uuid, p_days_forward integer DEFAULT 60)
RETURNS integer
~~~

Its recorded metadata is:

- Owner: postgres
- SECURITY DEFINER: true
- Function configuration: search_path=""
- ACL: {postgres=X/postgres} (no execution grant to PUBLIC, anon, authenticated or service_role)

The function already converts a schedule's local start date/time using:

~~~sql
(v_day + v_schedule.local_start_time) AT TIME ZONE v_schedule.time_zone
~~~

The bug is earlier in the function: both generation-window boundaries use database CURRENT_DATE:

~~~sql
v_until := LEAST(
    COALESCE(v_schedule.ends_on, CURRENT_DATE + p_days_forward),
    CURRENT_DATE + p_days_forward
);

-- The generate_series lower bound also uses CURRENT_DATE.
GREATEST(v_schedule.starts_on, CURRENT_DATE)::timestamp
~~~

Consequently, a schedule can be converted correctly to an instant but still have the wrong set of local calendar dates generated. Churches whose IANA time zone is ahead of or behind the database timezone can lose the next occurrence or start generation from the wrong day.

The live schema stores the IANA zone on each attendance schedule. This fix does not require a new church timezone column, a table change, a new RPC, or a change to the browser contract.

## Minimal forward-only correction

Create the migration filename with the Supabase CLI from the repository root first:

~~~powershell
npx --yes supabase@3.6.0 migration new fix_attendance_schedule_local_date_window
~~~

Then use the following replacement definition in that generated migration. It intentionally keeps the existing function identity, signature, default argument, return type, SECURITY DEFINER, and empty search path.

~~~sql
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
     WHERE s.id=p_schedule_id
       AND s.is_active=true;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Attendance schedule not found or inactive.'
            USING ERRCODE='P0002';
    END IF;

    IF p_days_forward IS NULL OR p_days_forward NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Session generation window must be between 1 and 120 days.'
            USING ERRCODE='22023';
    END IF;

    v_local_today := (
        pg_catalog.statement_timestamp()
        AT TIME ZONE v_schedule.time_zone
    )::date;

    v_until := LEAST(
        COALESCE(v_schedule.ends_on,v_local_today+p_days_forward),
        v_local_today+p_days_forward
    );

    FOR v_day IN
        SELECT series_day::date
          FROM pg_catalog.generate_series(
              GREATEST(v_schedule.starts_on,v_local_today)::timestamp,
              v_until::timestamp,
              interval '1 day'
          ) AS series_day
         WHERE EXTRACT(DOW FROM series_day)::integer=v_schedule.day_of_week
           AND (
               ((series_day::date-v_schedule.starts_on)/7)
               % v_schedule.recurrence_interval_weeks
           )=0
    LOOP
        v_start_at := (v_day+v_schedule.local_start_time)
            AT TIME ZONE v_schedule.time_zone;

        INSERT INTO private.church_attendance_sessions(
            schedule_id,church_id,group_id,session_type,title,location,
            starts_at,ends_at,checkin_opens_at,checkin_closes_at,status,created_by
        )
        VALUES(
            v_schedule.id,v_schedule.church_id,v_schedule.group_id,
            v_schedule.session_type,v_schedule.title,v_schedule.location,
            v_start_at,
            v_start_at+pg_catalog.make_interval(mins=>v_schedule.duration_minutes),
            v_start_at-interval '60 minutes',
            v_start_at+pg_catalog.make_interval(mins=>v_schedule.duration_minutes)+interval '120 minutes',
            'scheduled',v_schedule.created_by
        )
        ON CONFLICT (schedule_id,starts_at) WHERE schedule_id IS NOT NULL DO NOTHING;

        GET DIAGNOSTICS v_inserted=ROW_COUNT;
        v_total:=v_total+v_inserted;
    END LOOP;

    RETURN v_total;
END;
$function$;
~~~

No GRANT, REVOKE, owner change, helper function or table alteration is required. CREATE OR REPLACE is deliberately used on the exact existing function identity; the runtime test must verify owner and ACL remain unchanged after replacement.

## Required isolated PostgreSQL regression cases

Run these only in the repository's disposable PostgreSQL 17 runtime fixture—not against shared Staging.

1. **Local date behind the database date:** set the test session timezone to Pacific/Kiritimati, use Pacific/Pago_Pago on the schedule, derive the schedule-local date from one captured statement_timestamp(), set both starts_on and ends_on to that date, and choose its weekday. Expanding a one-day window must insert exactly one session for that local date. This catches a database date that is one or two calendar days ahead.
2. **Local date ahead of the database date:** set the test session timezone to Pacific/Pago_Pago, use Pacific/Kiritimati on the schedule, set starts_on and ends_on to the next schedule-local date, and choose that weekday. A one-day expansion must insert exactly one session for the next local date. This catches the database window ending before the schedule's local window.
3. **Idempotency:** repeat expansion for the same schedule and assert zero additional rows and no duplicate (schedule_id, starts_at) values.
4. **Window bounds:** verify a future starts_on, an earlier ends_on, and the 1–120 day input validation retain their existing behaviour.
5. **Recurrence:** verify weekday and recurrence_interval_weeks behaviour is unchanged.
6. **DST conversion:** assert local-time conversion around the America/New_York spring and fall transitions. A read-only Staging query confirmed the PostgreSQL conversion examples: 2026-03-08 01:30 local → 06:30 UTC; 2026-03-08 03:30 local → 07:30 UTC; the ambiguous 2026-11-01 01:30 local resolves to 06:30 UTC. The tests should compare both the UTC instant and the rendered schedule-local wall time.
7. **Security regression:** after replacement, assert the same identity arguments and result type, owner postgres, prosecdef=true, search_path="", and no execution privilege for PUBLIC, anon, authenticated or service_role.

Also add a static assertion that the generator body contains the schedule-local statement_timestamp() AT TIME ZONE v_schedule.time_zone date calculation and no longer contains CURRENT_DATE.

## Release boundary

- Do not replay, repair or rename either historical attendance migration. The new fix must be a distinct, forward-only migration with a CLI-generated version.
- Do not apply the migration or replace the live Staging function during this workstream. First complete isolated runtime/static validation, schema/ledger provenance review, backup/recovery review and explicit Staging rollout approval.
- Keep PR #47 draft and branch-only. Vercel intentionally cancels work/*; do not bypass that guard.
- Production remains excluded.
