-- BelieversMeet Staging only
-- Draft migration: individual cross-church event invitations
-- Prepared from the inspected Staging definitions on 2026-11-28.
-- NOT EXECUTED. Review alongside the companion frontend change before use.
--
-- Intended behavior:
--   * Preserve can_manage_event() as the event-manager authorization boundary.
--   * Preserve church-wide invitations in events.invited_church_ids.
--   * Permit active, unblocked, church-linked profiles to be invited individually,
--     without requiring profile approval and without requiring same-church membership.
--   * Allow an active, unblocked profile with a pending 'invited' row to view/register
--     for that one event only.
--   * Keep direct table privileges and all RLS policies unchanged.
--   * Add a search RPC for the companion searchable member picker. Search requires
--     at least three characters and returns at most 50 minimal-result rows.
--
-- This migration deliberately does NOT alter event_attendees,
-- get_event_invitable_members(), church-wide invitation functions, public church
-- event listing, table constraints, table grants, or RLS policies.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Preflight failed: run this Staging migration as postgres so the SECURITY DEFINER search RPC has the trusted owner';
    END IF;

    IF to_regclass('public.events') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.events does not exist';
    END IF;
    IF to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.profiles does not exist';
    END IF;
    IF to_regclass('public.event_invitations') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.event_invitations does not exist';
    END IF;
    IF to_regclass('public.church_directory') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.church_directory does not exist';
    END IF;
    IF to_regclass('public.event_registrations') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.event_registrations does not exist';
    END IF;
    IF to_regclass('public.event_attendees') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.event_attendees does not exist';
    END IF;
    IF to_regrole('postgres') IS NULL
       OR to_regrole('anon') IS NULL
       OR to_regrole('authenticated') IS NULL
       OR to_regrole('service_role') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: expected Supabase roles are missing';
    END IF;
    IF to_regprocedure('public.search_event_invitable_members(uuid,text,integer)') IS NOT NULL THEN
        RAISE EXCEPTION 'Preflight failed: search_event_invitable_members(uuid,text,integer) already exists; inspect it before replacing anything';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        WHERE c.conrelid = 'public.event_invitations'::regclass
          AND c.conname = 'event_invitations_event_id_member_id_key'
          AND c.contype = 'u'
    ) THEN
        RAISE EXCEPTION 'Preflight failed: expected unique event/member invitation constraint is missing';
    END IF;
    IF to_regprocedure('public.can_manage_church_content(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.can_manage_church_content(uuid) does not exist';
    END IF;
    IF to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.is_super_admin() does not exist';
    END IF;
    IF to_regprocedure('public.can_manage_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.can_manage_event(uuid) does not exist';
    END IF;
    IF to_regprocedure('public.can_view_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.can_view_event(uuid) does not exist';
    END IF;
    IF to_regprocedure('public.is_current_user_active()') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.is_current_user_active() does not exist';
    END IF;
    IF to_regprocedure('public.invite_member_to_event(uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.invite_member_to_event(uuid,uuid) does not exist';
    END IF;
    IF to_regprocedure('public.register_for_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.register_for_event(uuid) does not exist';
    END IF;
END;
$preflight$;

-- New, bounded search endpoint for the companion admin member-picker UI.
-- Requires an authorized manager for the specified existing event.
-- Does not expose email addresses or profile approval state.
CREATE OR REPLACE FUNCTION public.search_event_invitable_members(
    p_event_id uuid,
    p_search text,
    p_limit integer DEFAULT 20
)
RETURNS TABLE (
    id uuid,
    full_name text,
    church_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_search text := pg_catalog.btrim(COALESCE(p_search, ''));
BEGIN
    IF p_event_id IS NULL
       OR NOT EXISTS (
            SELECT 1
            FROM public.events e
            WHERE e.id = p_event_id
       )
    THEN
        RAISE EXCEPTION 'A valid event is required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to invite members.'
            USING ERRCODE = '42501';
    END IF;

    -- Avoid broad directory enumeration from empty or very short searches.
    IF pg_catalog.char_length(v_search) < 3 THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT
        p.id,
        COALESCE(
            NULLIF(pg_catalog.btrim(p.full_name), ''),
            NULLIF(pg_catalog.btrim(p.display_name), ''),
            NULLIF(pg_catalog.btrim(p.username), ''),
            'Member'
        ) AS full_name,
        COALESCE(cd.name, 'Church not listed') AS church_name
    FROM public.profiles p
    LEFT JOIN public.church_directory cd
        ON cd.id = p.church_id
    WHERE p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false
      AND p.church_id IS NOT NULL
      -- Profile approval is intentionally not required for an individual invite.
      AND (
          pg_catalog.strpos(
              pg_catalog.lower(COALESCE(p.full_name, '')),
              pg_catalog.lower(v_search)
          ) > 0
          OR pg_catalog.strpos(
              pg_catalog.lower(COALESCE(p.display_name, '')),
              pg_catalog.lower(v_search)
          ) > 0
          OR pg_catalog.strpos(
              pg_catalog.lower(COALESCE(p.username, '')),
              pg_catalog.lower(v_search)
          ) > 0
      )
    ORDER BY
        pg_catalog.lower(
            COALESCE(
                NULLIF(pg_catalog.btrim(p.full_name), ''),
                NULLIF(pg_catalog.btrim(p.display_name), ''),
                NULLIF(pg_catalog.btrim(p.username), ''),
                'Member'
            )
        ),
        pg_catalog.lower(COALESCE(cd.name, ''))
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 20), 50));
END;
$function$;

-- Keep the SECURITY DEFINER owner aligned with the existing trusted RPCs.
-- Run this migration from the Supabase SQL Editor as postgres.
ALTER FUNCTION public.search_event_invitable_members(uuid, text, integer)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.search_event_invitable_members(uuid, text, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.search_event_invitable_members(uuid, text, integer)
    TO authenticated;

COMMENT ON FUNCTION public.search_event_invitable_members(uuid, text, integer)
IS 'Authorized, bounded member search for an event manager; active unblocked church-linked profiles only; profile approval is not required for individual invitations.';

-- Revise individual invitation creation only. Church-wide invitations are untouched.
CREATE OR REPLACE FUNCTION public.invite_member_to_event(
    p_event_id uuid,
    p_member_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_member_church_id uuid;
    v_invitation_id uuid;
BEGIN
    IF p_event_id IS NULL OR p_member_id IS NULL THEN
        RAISE EXCEPTION 'An event and member are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.events e
        WHERE e.id = p_event_id
    ) THEN
        RAISE EXCEPTION 'The selected event does not exist.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Preserve the existing event ownership/role authorization boundary.
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to invite members.'
            USING ERRCODE = '42501';
    END IF;

    -- Keep the existing active, unblocked, church-linked target requirements.
    -- Deliberately remove the profile-approval and same-church restrictions.
    SELECT p.church_id
      INTO v_member_church_id
      FROM public.profiles p
     WHERE p.id = p_member_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF NOT FOUND OR v_member_church_id IS NULL THEN
        RAISE EXCEPTION 'The selected member is not eligible for invitation.'
            USING ERRCODE = '22023';
    END IF;

    -- Preserve the existing event/member uniqueness behavior and reset an
    -- existing invitation to its established 'invited' status on re-invite.
    INSERT INTO public.event_invitations (event_id, member_id)
    VALUES (p_event_id, p_member_id)
    ON CONFLICT (event_id, member_id)
    DO UPDATE SET status = 'invited'
    RETURNING id INTO v_invitation_id;

    RETURN v_invitation_id;
END;
$function$;

-- Add exact-user/event visibility without adding that user's church to
-- events.invited_church_ids. Preserve existing public, Super Admin, and
-- church/host/church-wide visibility paths.
CREATE OR REPLACE FUNCTION public.can_view_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.events AS e
        WHERE e.id = p_event_id
          AND (
              public.is_super_admin()

              OR (
                  e.church_id IS NULL
                  AND e.host_church_id IS NULL
              )

              OR (
                  auth.uid() IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS viewer
                      JOIN public.church_directory AS viewer_church
                        ON viewer_church.id = viewer.church_id
                      WHERE viewer.id = auth.uid()
                        AND viewer.status = 'active'
                        AND COALESCE(viewer.is_blocked, false) = false

                        AND (
                            viewer.is_approved IS TRUE
                            OR (
                                viewer.role = 'church_admin'
                                AND public.can_manage_church_content(
                                    viewer.church_id
                                )
                            )
                        )

                        AND (
                            e.church_id = viewer.church_id
                            OR e.host_church_id = viewer.church_id
                            OR e.invited_church_ids
                               @> ARRAY[viewer.church_id]
                        )
                  )
              )

              OR (
                  auth.uid() IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS invited_viewer
                      JOIN public.event_invitations AS ei
                        ON ei.member_id = invited_viewer.id
                       AND ei.event_id = e.id
                       AND ei.status = 'invited'
                      WHERE invited_viewer.id = auth.uid()
                        AND invited_viewer.status = 'active'
                        AND COALESCE(invited_viewer.is_blocked, false) = false
                  )
              )
          )
    );
$function$;

-- Permit registration for an otherwise-unapproved profile only when that
-- exact profile has an active 'invited' row for this exact event.
-- is_current_user_active() remains mandatory and unchanged.
CREATE OR REPLACE FUNCTION public.register_for_event(p_event_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_name text;
    v_email text;
    v_registration_id uuid;
BEGIN
    IF auth.uid() IS NULL
       OR NOT public.is_current_user_active()
       OR NOT EXISTS (
           SELECT 1
           FROM public.profiles p
           WHERE p.id = auth.uid()
             AND (
                 p.is_approved IS TRUE
                 OR EXISTS (
                     SELECT 1
                     FROM public.event_invitations ei
                     WHERE ei.event_id = p_event_id
                       AND ei.member_id = p.id
                       AND ei.status = 'invited'
                 )
             )
       )
    THEN
        RAISE EXCEPTION
            'An approved active account or an active individual event invitation is required.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT public.can_view_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to register for this event.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.full_name, COALESCE(p.email, auth.jwt() ->> 'email')
      INTO v_name, v_email
      FROM public.profiles p
     WHERE p.id = auth.uid();

    INSERT INTO public.event_registrations (
        event_id, profile_id, user_id,
        attendee_name, attendee_email,
        amount_paid, is_free
    )
    VALUES (
        p_event_id, auth.uid(), auth.uid(),
        v_name, v_email, 0, false
    )
    RETURNING id INTO v_registration_id;

    RETURN v_registration_id;
END;
$function$;

DO $postflight$
BEGIN
    IF pg_catalog.pg_get_userbyid((
        SELECT p.proowner
        FROM pg_catalog.pg_proc p
        WHERE p.oid = 'public.search_event_invitable_members(uuid,text,integer)'::regprocedure
    )) <> 'postgres' THEN
        RAISE EXCEPTION 'Postflight failed: search RPC owner is not postgres';
    END IF;

    IF NOT (
        SELECT p.prosecdef
        FROM pg_catalog.pg_proc p
        WHERE p.oid = 'public.search_event_invitable_members(uuid,text,integer)'::regprocedure
    ) THEN
        RAISE EXCEPTION 'Postflight failed: search RPC is not SECURITY DEFINER';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE')
       OR pg_catalog.has_function_privilege('service_role', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: search RPC execution privileges do not match the intended policy';
    END IF;

    IF (
        SELECT count(*)
        FROM pg_catalog.pg_class c
        WHERE c.oid IN (
            'public.events'::regclass,
            'public.event_invitations'::regclass,
            'public.event_attendees'::regclass
        )
          AND c.relrowsecurity IS TRUE
          AND c.relforcerowsecurity IS FALSE
    ) <> 3 THEN
        RAISE EXCEPTION 'Postflight failed: expected RLS enabled and FORCE RLS disabled on events, event_invitations, and event_attendees';
    END IF;
END;
$postflight$;

COMMIT;

-- Post-migration verification (run separately after reviewing/executing):
-- SELECT
--   has_function_privilege('anon', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE') AS anon_can_search,
--   has_function_privilege('authenticated', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE') AS authenticated_can_search,
--   has_function_privilege('service_role', 'public.search_event_invitable_members(uuid,text,integer)', 'EXECUTE') AS service_role_can_search;
-- Expected: false, true, false.
-- Confirm the new SECURITY DEFINER function owner:
-- SELECT pg_get_userbyid(proowner) AS function_owner,
--        prosecdef AS security_definer
-- FROM pg_proc
-- WHERE oid = 'public.search_event_invitable_members(uuid,text,integer)'::regprocedure;
-- Expected: function_owner=postgres, security_definer=true.
--
-- Confirm RLS/policies/table grants remain unchanged:
-- SELECT relname, relrowsecurity, relforcerowsecurity
-- FROM pg_class
-- WHERE oid IN (
--   'public.events'::regclass,
--   'public.event_invitations'::regclass,
--   'public.event_attendees'::regclass
-- );
-- SELECT * FROM pg_policies
-- WHERE schemaname = 'public'
--   AND tablename IN ('events','event_invitations','event_attendees')
-- ORDER BY tablename, policyname;
