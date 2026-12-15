-- BelieversMeet: atomic volunteer signup capacity and serving-slot metadata.
-- Candidate migration for the dedicated Preview branch. Do not apply to shared Staging
-- until isolated-database validation and release review are complete.

BEGIN;

-- Remove permissive policies left by the original volunteer prototype.
-- PostgreSQL combines permissive policies with OR, so retaining an older
-- "everyone can read" policy would defeat the later scoped policies.
DROP POLICY IF EXISTS "Allow everyone to read volunteer_roster"
    ON public.volunteer_roster;
DROP POLICY IF EXISTS "Allow admins to insert volunteer_roster"
    ON public.volunteer_roster;
DROP POLICY IF EXISTS "Allow admins to update volunteer_roster"
    ON public.volunteer_roster;
DROP POLICY IF EXISTS "Allow admins to delete volunteer_roster"
    ON public.volunteer_roster;
DROP POLICY IF EXISTS "Allow users to sign up for open slots"
    ON public.volunteer_roster;
DROP POLICY IF EXISTS "Allow users to sign up and manage their volunteer slots"
    ON public.volunteer_roster;

DROP POLICY IF EXISTS "Allow everyone to read volunteer_signups"
    ON public.volunteer_signups;
DROP POLICY IF EXISTS "Allow authenticated users to insert their own signup"
    ON public.volunteer_signups;
DROP POLICY IF EXISTS "Allow users to delete their own signup or admins to delete any"
    ON public.volunteer_signups;

-- Enforce event visibility on the base table too. The public-safe view is
-- not an authorization boundary by itself because clients also have column
-- SELECT grants on volunteer_roster.
DROP POLICY IF EXISTS volunteer_roster_anon_active_select
    ON public.volunteer_roster;
CREATE POLICY volunteer_roster_anon_active_select
ON public.volunteer_roster
FOR SELECT TO anon
USING (
    church_id IS NOT NULL
    AND is_active IS TRUE
    AND public.is_approved_public_church(church_id)
    AND (event_id IS NULL OR public.can_view_event(event_id))
);

DROP POLICY IF EXISTS volunteer_roster_authenticated_select
    ON public.volunteer_roster;
CREATE POLICY volunteer_roster_authenticated_select
ON public.volunteer_roster
FOR SELECT TO authenticated
USING (
    church_id IS NOT NULL
    AND (
        (
            is_active IS TRUE
            AND public.is_approved_public_church(church_id)
            AND (event_id IS NULL OR public.can_view_event(event_id))
        )
        OR public.can_manage_church_content(church_id)
    )
);

-- Event-linked serving slots must belong to the church that manages the event.
-- General church serving slots (event_id IS NULL) remain supported.
DROP POLICY IF EXISTS volunteer_roster_manager_insert
    ON public.volunteer_roster;
CREATE POLICY volunteer_roster_manager_insert
ON public.volunteer_roster
FOR INSERT TO authenticated
WITH CHECK (
    church_id IS NOT NULL
    AND public.can_manage_church_content(church_id)
    AND (
        event_id IS NULL
        OR EXISTS (
            SELECT 1
            FROM public.events AS e
            WHERE e.id = volunteer_roster.event_id
              AND COALESCE(e.church_id, e.host_church_id) = volunteer_roster.church_id
              AND public.can_manage_event(e.id)
        )
    )
);

ALTER TABLE public.volunteer_roster
    ADD COLUMN IF NOT EXISTS role text NOT NULL DEFAULT 'General Volunteer',
    ADD COLUMN IF NOT EXISTS starts_at timestamptz;

-- role existed in an earlier volunteer schema with a different default and
-- nullable definition. ADD COLUMN IF NOT EXISTS does not normalize that case.
UPDATE public.volunteer_roster
SET role = 'General Volunteer'
WHERE role IS NULL;

ALTER TABLE public.volunteer_roster
    ALTER COLUMN role SET DEFAULT 'General Volunteer',
    ALTER COLUMN role SET NOT NULL;

DO $constraint$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.volunteer_roster'::regclass
          AND conname = 'volunteer_roster_max_capacity_positive_chk'
    ) THEN
        ALTER TABLE public.volunteer_roster
            ADD CONSTRAINT volunteer_roster_max_capacity_positive_chk
            CHECK (max_capacity IS NULL OR max_capacity > 0);
    END IF;
END;
$constraint$;

-- Keep the existing public-safe view security-invoker and add only the two
-- non-sensitive fields needed by volunteer discovery.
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
    role,
    starts_at,
    event_id
FROM public.volunteer_roster
WHERE event_id IS NULL OR public.can_view_event(event_id);

GRANT SELECT (role, starts_at, event_id)
    ON TABLE public.volunteer_roster TO anon, authenticated;
GRANT INSERT (role, starts_at, event_id)
    ON TABLE public.volunteer_roster TO authenticated;

-- Browser clients must not bypass the capacity lock by inserting directly.
DROP POLICY IF EXISTS volunteer_signups_own_insert
    ON public.volunteer_signups;
REVOKE INSERT ON TABLE public.volunteer_signups
    FROM PUBLIC, anon, authenticated;
REVOKE INSERT (
    slot_id, user_id, full_name, user_email, slot_title, slot_name
)
ON TABLE public.volunteer_signups
FROM PUBLIC, anon, authenticated;

-- Browser clients use the narrowly scoped cancellation RPC as well.
DROP POLICY IF EXISTS volunteer_signups_own_delete
    ON public.volunteer_signups;
REVOKE DELETE ON TABLE public.volunteer_signups
    FROM PUBLIC, anon, authenticated;

-- Count-only summaries obey the same event visibility rule as the roster.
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
        r.id,
        COUNT(s.id),
        COALESCE(BOOL_OR(s.user_id = auth.uid()), FALSE)
    FROM public.volunteer_roster AS r
    LEFT JOIN public.volunteer_signups AS s
        ON s.slot_id = r.id
    WHERE auth.uid() IS NOT NULL
      AND EXISTS (
          SELECT 1
          FROM public.profiles AS p
          WHERE p.id = auth.uid()
            AND p.status = 'active'
            AND COALESCE(p.is_blocked, false) = false
      )
      AND r.id = ANY(COALESCE(p_slot_ids, ARRAY[]::uuid[]))
      AND r.is_active IS TRUE
      AND r.church_id IS NOT NULL
      AND public.is_approved_public_church(r.church_id)
      AND (r.event_id IS NULL OR public.can_view_event(r.event_id))
    GROUP BY r.id;
$function$;

ALTER FUNCTION public.get_volunteer_slot_summaries(uuid[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_volunteer_slot_summaries(uuid[])
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_volunteer_slot_summaries(uuid[])
    TO authenticated;

CREATE OR REPLACE FUNCTION public.sign_up_for_volunteer_slot(
    p_slot_id uuid
)
RETURNS TABLE (
    signup_id uuid,
    slot_id uuid,
    signup_count bigint,
    max_capacity integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_full_name text;
    v_email text;
    v_phone text;
    v_slot public.volunteer_roster%ROWTYPE;
    v_capacity integer;
    v_signup_count bigint;
    v_signup_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to sign up.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        p.full_name,
        COALESCE(p.email, auth.jwt() ->> 'email'),
        p.phone
    INTO v_full_name, v_email, v_phone
    FROM public.profiles AS p
    WHERE p.id = v_actor_id
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked BelieversMeet account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_slot_id IS NULL THEN
        RAISE EXCEPTION 'A serving opportunity is required.'
            USING ERRCODE = '22023';
    END IF;

    -- Serializes signups for this slot. The capacity count runs after this
    -- lock is acquired, so concurrent requests cannot claim the same final place.
    SELECT r.*
    INTO v_slot
    FROM public.volunteer_roster AS r
    WHERE r.id = p_slot_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected serving opportunity was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_slot.is_active IS NOT TRUE THEN
        RAISE EXCEPTION 'This serving opportunity is no longer open.'
            USING ERRCODE = '55000';
    END IF;

    -- Event-scoped volunteer shifts follow the same visibility rule as their event.
    -- An invite-only event's shifts cannot be claimed before the invited church accepts.
    IF v_slot.event_id IS NOT NULL
       AND NOT public.can_view_event(v_slot.event_id) THEN
        RAISE EXCEPTION 'You are not authorised to volunteer for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_slot.church_id IS NULL
       OR NOT public.is_approved_public_church(v_slot.church_id) THEN
        RAISE EXCEPTION 'This serving opportunity is not attached to an approved church.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.volunteer_signups AS existing
        WHERE existing.slot_id = p_slot_id
          AND existing.user_id = v_actor_id
    ) THEN
        RAISE EXCEPTION 'VOLUNTEER_ALREADY_SIGNED_UP'
            USING ERRCODE = '23505';
    END IF;

    v_capacity := GREATEST(COALESCE(v_slot.max_capacity, 5), 1);

    SELECT COUNT(*)
    INTO v_signup_count
    FROM public.volunteer_signups AS existing
    WHERE existing.slot_id = p_slot_id;

    IF v_signup_count >= v_capacity THEN
        RAISE EXCEPTION 'VOLUNTEER_SLOT_FULL'
            USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO public.volunteer_signups (
        slot_id,
        user_id,
        full_name,
        email,
        phone,
        slot_title,
        slot_name,
        user_email
    )
    VALUES (
        p_slot_id,
        v_actor_id,
        v_full_name,
        v_email,
        v_phone,
        v_slot.title,
        v_slot.title,
        v_email
    )
    RETURNING id INTO v_signup_id;

    RETURN QUERY
    SELECT
        v_signup_id,
        p_slot_id,
        v_signup_count + 1,
        v_capacity;
END;
$function$;

ALTER FUNCTION public.sign_up_for_volunteer_slot(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sign_up_for_volunteer_slot(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sign_up_for_volunteer_slot(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_my_volunteer_signup(
    p_slot_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_deleted integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to cancel a volunteer signup.'
            USING ERRCODE = '42501';
    END IF;

    IF p_slot_id IS NULL THEN
        RAISE EXCEPTION 'A serving opportunity is required.'
            USING ERRCODE = '22023';
    END IF;

    DELETE FROM public.volunteer_signups AS s
    WHERE s.slot_id = p_slot_id
      AND s.user_id = v_actor_id;

    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted > 0;
END;
$function$;

ALTER FUNCTION public.cancel_my_volunteer_signup(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.cancel_my_volunteer_signup(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_my_volunteer_signup(uuid)
    TO authenticated;

-- New return shape leaves the previous RPC signature and result type unchanged.
CREATE OR REPLACE FUNCTION public.get_admin_volunteer_roster_v2(
    p_church_id uuid
)
RETURNS TABLE (
    id uuid,
    title text,
    event_date date,
    description text,
    assigned_user_id uuid,
    created_at timestamptz,
    event_id uuid,
    church_id uuid,
    max_capacity integer,
    is_active boolean,
    role text,
    starts_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        r.id,
        r.title,
        r.event_date,
        r.description,
        r.assigned_user_id,
        r.created_at,
        r.event_id,
        r.church_id,
        r.max_capacity,
        r.is_active,
        r.role,
        r.starts_at
    FROM public.volunteer_roster AS r
    WHERE (p_church_id IS NULL OR r.church_id = p_church_id)
      AND (
          (p_church_id IS NOT NULL AND public.can_manage_church_content(p_church_id))
          OR (p_church_id IS NULL AND public.is_super_admin())
      )
    ORDER BY COALESCE(r.starts_at, r.event_date::timestamptz) ASC;
$function$;

ALTER FUNCTION public.get_admin_volunteer_roster_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_admin_volunteer_roster_v2(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_admin_volunteer_roster_v2(uuid)
    TO authenticated;

COMMIT;
