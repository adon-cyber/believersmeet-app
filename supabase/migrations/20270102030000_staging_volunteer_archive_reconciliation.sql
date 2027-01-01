-- Restore the missing volunteer-slot archive lifecycle without replaying
-- the larger 2026 ministry migrations, which also change group chat and visitor access.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Volunteer archive reconciliation must run as postgres.';
    END IF;

    IF to_regclass('public.volunteer_roster') IS NULL
       OR to_regclass('public.volunteer_signups') IS NULL
       OR to_regclass('public.church_volunteer_roster') IS NULL
       OR to_regprocedure('public.is_approved_public_church(uuid)') IS NULL
       OR to_regprocedure('public.can_manage_church_content(uuid)') IS NULL
       OR to_regprocedure('public.get_volunteer_slot_summaries(uuid[])') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('auth.jwt()') IS NULL THEN
        RAISE EXCEPTION 'Volunteer archive reconciliation prerequisites are missing.';
    END IF;
END;
$preflight$;

ALTER TABLE public.volunteer_roster
    ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false;

ALTER TABLE public.volunteer_roster
    ADD COLUMN IF NOT EXISTS archived_at timestamptz;

-- Archive historical slots before changing the policies or view. This is the
-- only existing-row data update in this migration.
UPDATE public.volunteer_roster
   SET is_active = false,
       is_archived = true,
       archived_at = COALESCE(archived_at, pg_catalog.clock_timestamp())
 WHERE event_date IS NOT NULL
   AND event_date < (
        pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
   )::date
   AND (is_archived IS FALSE OR is_active IS TRUE);

CREATE OR REPLACE FUNCTION private.archive_past_volunteer_slot_before_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
    v_today date := (
        pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
    )::date;
BEGIN
    IF NEW.event_date IS NOT NULL AND NEW.event_date < v_today THEN
        NEW.is_active := false;
        NEW.is_archived := true;
        NEW.archived_at := COALESCE(NEW.archived_at, pg_catalog.clock_timestamp());
    ELSIF NEW.is_archived IS TRUE THEN
        NEW.is_active := false;
        NEW.archived_at := COALESCE(NEW.archived_at, pg_catalog.clock_timestamp());
    ELSE
        NEW.archived_at := NULL;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.archive_past_volunteer_slot_before_write() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.archive_past_volunteer_slot_before_write()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_archive_past_volunteer_slot_before_write
    ON public.volunteer_roster;

CREATE TRIGGER trg_archive_past_volunteer_slot_before_write
BEFORE INSERT OR UPDATE OF event_date, is_active, is_archived
ON public.volunteer_roster
FOR EACH ROW
EXECUTE FUNCTION private.archive_past_volunteer_slot_before_write();

CREATE OR REPLACE FUNCTION public.archive_past_church_volunteer_slots()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_archived integer;
BEGIN
    UPDATE public.volunteer_roster
       SET is_active = false,
           is_archived = true,
           archived_at = COALESCE(archived_at, pg_catalog.clock_timestamp())
     WHERE event_date IS NOT NULL
       AND event_date < (
            pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
       )::date
       AND (is_archived IS FALSE OR is_active IS TRUE);

    GET DIAGNOSTICS v_archived = ROW_COUNT;
    RETURN v_archived;
END;
$function$;

ALTER FUNCTION public.archive_past_church_volunteer_slots() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.archive_past_church_volunteer_slots()
    FROM PUBLIC, anon, authenticated, service_role;

-- Keep the established public view while adding archive metadata at the end.
CREATE OR REPLACE VIEW public.church_volunteer_roster
WITH (security_barrier = true, security_invoker = true)
AS
SELECT
    id,
    title,
    description,
    event_date,
    church_id,
    max_capacity,
    is_active,
    is_archived,
    archived_at
FROM public.volunteer_roster;

DROP POLICY IF EXISTS volunteer_roster_anon_active_select
    ON public.volunteer_roster;
CREATE POLICY volunteer_roster_anon_active_select
ON public.volunteer_roster
FOR SELECT
TO anon
USING (
    church_id IS NOT NULL
    AND is_active IS TRUE
    AND is_archived IS FALSE
    AND (
        event_date IS NULL
        OR event_date >= (
            pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
        )::date
    )
    AND public.is_approved_public_church(church_id)
);

DROP POLICY IF EXISTS volunteer_roster_authenticated_select
    ON public.volunteer_roster;
CREATE POLICY volunteer_roster_authenticated_select
ON public.volunteer_roster
FOR SELECT
TO authenticated
USING (
    church_id IS NOT NULL
    AND (
        (
            is_active IS TRUE
            AND is_archived IS FALSE
            AND (
                event_date IS NULL
                OR event_date >= (
                    pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
                )::date
            )
            AND public.is_approved_public_church(church_id)
        )
        OR public.can_manage_church_content(church_id)
    )
);

DROP POLICY IF EXISTS volunteer_signups_own_insert
    ON public.volunteer_signups;
CREATE POLICY volunteer_signups_own_insert
ON public.volunteer_signups
FOR INSERT
TO authenticated
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND slot_id IS NOT NULL
    AND (
        user_email IS NULL
        OR user_email = COALESCE((SELECT auth.jwt()) ->> 'email', '')
    )
    AND EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        WHERE profile.id = (SELECT auth.uid())
          AND profile.status = 'active'
          AND profile.is_blocked IS FALSE
    )
    AND EXISTS (
        SELECT 1
        FROM public.volunteer_roster AS roster
        WHERE roster.id = volunteer_signups.slot_id
          AND roster.is_active IS TRUE
          AND roster.is_archived IS FALSE
          AND (
              roster.event_date IS NULL
              OR roster.event_date >= (
                  pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
              )::date
          )
          AND roster.church_id IS NOT NULL
          AND public.is_approved_public_church(roster.church_id)
    )
);

CREATE OR REPLACE FUNCTION public.get_volunteer_slot_summaries(
    p_slot_ids uuid[]
)
RETURNS TABLE (
    slot_id uuid,
    signup_count bigint,
    is_signed_up_by_me boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        roster.id,
        pg_catalog.count(signup.id),
        COALESCE(pg_catalog.bool_or(signup.user_id = auth.uid()), false)
    FROM public.volunteer_roster AS roster
    LEFT JOIN public.volunteer_signups AS signup
        ON signup.slot_id = roster.id
    WHERE auth.uid() IS NOT NULL
      AND EXISTS (
          SELECT 1
          FROM public.profiles AS profile
          WHERE profile.id = auth.uid()
            AND profile.status = 'active'
            AND profile.is_blocked IS FALSE
      )
      AND roster.id = ANY(COALESCE(p_slot_ids, ARRAY[]::uuid[]))
      AND roster.is_active IS TRUE
      AND roster.is_archived IS FALSE
      AND (
          roster.event_date IS NULL
          OR roster.event_date >= (
              pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
          )::date
      )
      AND roster.church_id IS NOT NULL
      AND public.is_approved_public_church(roster.church_id)
    GROUP BY roster.id;
$function$;

ALTER FUNCTION public.get_volunteer_slot_summaries(uuid[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_volunteer_slot_summaries(uuid[])
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_volunteer_slot_summaries(uuid[])
    TO authenticated;

-- Midnight Kampala time. Replacing the named job makes repeat application safe.
DO $cron_schedule$
DECLARE
    v_job_id bigint;
BEGIN
    IF to_regnamespace('cron') IS NOT NULL
       AND to_regprocedure('cron.schedule(text,text,text)') IS NOT NULL
       AND to_regprocedure('cron.unschedule(bigint)') IS NOT NULL THEN
        FOR v_job_id IN EXECUTE
            'SELECT jobid FROM cron.job WHERE jobname = $1'
            USING 'bm-archive-past-volunteer-slots'
        LOOP
            EXECUTE 'SELECT cron.unschedule($1)' USING v_job_id;
        END LOOP;

        EXECUTE 'SELECT cron.schedule($1, $2, $3)'
        USING
            'bm-archive-past-volunteer-slots',
            '0 21 * * *',
            'SELECT public.archive_past_church_volunteer_slots();';
    END IF;
END;
$cron_schedule$;

COMMENT ON COLUMN public.volunteer_roster.is_archived IS
'Automatically set when a dated volunteer slot passes in Africa/Kampala. Archived slots remain in the church roster for management history and cannot accept signups.';
COMMENT ON COLUMN public.volunteer_roster.archived_at IS
'Timestamptz when the volunteer slot was archived after its event date passed.';

NOTIFY pgrst, 'reload schema';
COMMIT;
