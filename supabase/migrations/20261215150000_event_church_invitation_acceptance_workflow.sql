-- BelieversMeet: formal church-to-church event invitations.
-- Existing event_invitations remains the separate individual-member invitation feature.
-- Candidate migration for isolated Preview review; do not apply to shared Staging yet.

BEGIN;

CREATE TABLE IF NOT EXISTS public.event_church_invitations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
    host_church_id uuid REFERENCES public.churches(id) ON DELETE SET NULL,
    invited_church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    status text NOT NULL DEFAULT 'pending',
    invitation_note text,
    response_note text,
    coordinator_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    expected_headcount integer,
    legacy_access boolean NOT NULL DEFAULT false,
    invited_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    responded_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    invited_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    responded_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_church_invitations_status_chk
        CHECK (status IN ('pending', 'accepted', 'declined', 'withdrawn')),
    CONSTRAINT event_church_invitations_headcount_chk
        CHECK (expected_headcount IS NULL OR expected_headcount BETWEEN 0 AND 50000),
    CONSTRAINT event_church_invitations_invitation_note_chk
        CHECK (invitation_note IS NULL OR pg_catalog.char_length(invitation_note) <= 2000),
    CONSTRAINT event_church_invitations_response_note_chk
        CHECK (response_note IS NULL OR pg_catalog.char_length(response_note) <= 2000),
    CONSTRAINT event_church_invitations_event_church_key
        UNIQUE (event_id, invited_church_id)
);

CREATE INDEX IF NOT EXISTS event_church_invitations_invited_status_idx
    ON public.event_church_invitations (invited_church_id, status, invited_at DESC);

CREATE INDEX IF NOT EXISTS event_church_invitations_event_status_idx
    ON public.event_church_invitations (event_id, status, invited_at DESC);

ALTER TABLE public.event_church_invitations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.event_church_invitations
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS public.event_church_invitation_activity (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invitation_id uuid NOT NULL REFERENCES public.event_church_invitations(id) ON DELETE CASCADE,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
    host_church_id uuid REFERENCES public.churches(id) ON DELETE SET NULL,
    invited_church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    action text NOT NULL,
    old_status text,
    new_status text,
    details jsonb NOT NULL DEFAULT '{}'::jsonb,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_church_invitation_activity_action_chk
        CHECK (action IN ('invited', 'reinvited', 'accepted', 'declined'))
);

ALTER TABLE public.event_church_invitation_activity ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.event_church_invitation_activity
    FROM PUBLIC, anon, authenticated, service_role;

-- Preserve already-granted access. Historical array entries are represented as
-- accepted legacy invitations but are not assigned invented response metadata.
INSERT INTO public.event_church_invitations (
    event_id,
    host_church_id,
    invited_church_id,
    status,
    legacy_access,
    invitation_note,
    invited_by,
    invited_at
)
SELECT
    e.id,
    COALESCE(e.church_id, e.host_church_id),
    invited.church_id,
    'accepted',
    true,
    'Existing event access preserved during the church invitation workflow upgrade.',
    e.created_by,
    COALESCE(e.created_at, pg_catalog.clock_timestamp())
FROM public.events AS e
CROSS JOIN LATERAL pg_catalog.unnest(
    COALESCE(e.invited_church_ids, ARRAY[]::uuid[])
) AS invited(church_id)
JOIN public.churches AS invited_church
  ON invited_church.id = invited.church_id
WHERE invited.church_id IS NOT NULL
  AND invited.church_id IS DISTINCT FROM COALESCE(e.church_id, e.host_church_id)
ON CONFLICT (event_id, invited_church_id) DO NOTHING;

-- The old two-argument RPC is replaced. Inviting no longer grants event access;
-- the target church must accept from its Church Admin inbox first.
DROP FUNCTION IF EXISTS public.invite_church_to_event(uuid, uuid);

CREATE OR REPLACE FUNCTION public.invite_church_to_event(
    p_event_id uuid,
    p_target_church_id uuid,
    p_invitation_note text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event public.events%ROWTYPE;
    v_host_church_id uuid;
    v_invitation_id uuid;
    v_old_status text;
    v_actor uuid := auth.uid();
    v_event_title text;
    v_host_name text;
    v_invitation_note text := NULLIF(pg_catalog.btrim(p_invitation_note), '');
BEGIN
    IF p_event_id IS NULL OR p_target_church_id IS NULL THEN
        RAISE EXCEPTION 'An event and invited church are required.'
            USING ERRCODE = '22023';
    END IF;

    IF v_invitation_note IS NOT NULL
       AND pg_catalog.char_length(v_invitation_note) > 2000 THEN
        RAISE EXCEPTION 'Invitation note cannot exceed 2,000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT e.*
      INTO v_event
      FROM public.events AS e
     WHERE e.id = p_event_id
     FOR UPDATE;

    IF NOT FOUND OR NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to invite churches to this event.'
            USING ERRCODE = '42501';
    END IF;

    v_host_church_id := COALESCE(v_event.church_id, v_event.host_church_id);
    IF p_target_church_id = v_host_church_id THEN
        RAISE EXCEPTION 'A church cannot invite itself to its own event.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.church_directory AS cd
        WHERE cd.id = p_target_church_id
    ) THEN
        RAISE EXCEPTION 'The selected church is not an approved church.'
            USING ERRCODE = '22023';
    END IF;

    IF COALESCE(v_event.invited_church_ids, ARRAY[]::uuid[]) @> ARRAY[p_target_church_id] THEN
        -- Backfill normally creates this row; this branch also protects old data
        -- if an event array was changed concurrently before the migration.
        INSERT INTO public.event_church_invitations (
            event_id, host_church_id, invited_church_id, status, legacy_access,
            invitation_note, invited_by
        )
        VALUES (
            p_event_id, v_host_church_id, p_target_church_id, 'accepted', true,
            'Existing event access preserved.', v_actor
        )
        ON CONFLICT (event_id, invited_church_id) DO NOTHING;
        RETURN false;
    END IF;

    SELECT i.id, i.status
      INTO v_invitation_id, v_old_status
      FROM public.event_church_invitations AS i
     WHERE i.event_id = p_event_id
       AND i.invited_church_id = p_target_church_id
     FOR UPDATE;

    IF FOUND AND v_old_status IN ('pending', 'accepted') THEN
        RETURN false;
    END IF;

    IF v_invitation_id IS NULL THEN
        INSERT INTO public.event_church_invitations (
            event_id, host_church_id, invited_church_id, status,
            invitation_note, invited_by
        )
        VALUES (
            p_event_id, v_host_church_id, p_target_church_id, 'pending',
            v_invitation_note, v_actor
        )
        RETURNING id INTO v_invitation_id;
    ELSE
        UPDATE public.event_church_invitations
           SET host_church_id = v_host_church_id,
               status = 'pending',
               invitation_note = v_invitation_note,
               response_note = NULL,
               coordinator_user_id = NULL,
               expected_headcount = NULL,
               legacy_access = false,
               invited_by = v_actor,
               responded_by = NULL,
               invited_at = pg_catalog.clock_timestamp(),
               responded_at = NULL,
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_invitation_id;
    END IF;

    INSERT INTO public.event_church_invitation_activity (
        invitation_id, event_id, host_church_id, invited_church_id,
        actor_user_id, action, old_status, new_status
    )
    VALUES (
        v_invitation_id, p_event_id, v_host_church_id, p_target_church_id,
        v_actor, CASE WHEN v_old_status IS NULL THEN 'invited' ELSE 'reinvited' END,
        v_old_status, 'pending'
    );

    SELECT e.title, h.name
      INTO v_event_title, v_host_name
      FROM public.events AS e
      LEFT JOIN public.churches AS h
        ON h.id = v_host_church_id
     WHERE e.id = p_event_id;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    SELECT
        p.id,
        'New church event invitation',
        COALESCE(v_host_name, 'A partner church') || ' invited your church to participate in "' ||
            COALESCE(v_event_title, 'an event') || '". Open Events & Invitations to respond.',
        false,
        'event_invitation',
        v_actor,
        p_target_church_id,
        '/admin.html?tab=registrations'
    FROM public.profiles AS p
    WHERE p.church_id = p_target_church_id
      AND p.role = 'church_admin'
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false;

    RETURN true;
END;
$function$;

ALTER FUNCTION public.invite_church_to_event(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.invite_church_to_event(uuid, uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.invite_church_to_event(uuid, uuid, text)
    TO authenticated;

-- Only the event host/admin can see partner church responses.
CREATE OR REPLACE FUNCTION public.get_event_church_invitations(
    p_event_id uuid
)
RETURNS TABLE (
    invitation_id uuid,
    invited_church_id uuid,
    invited_church_name text,
    invited_church_logo_url text,
    status text,
    invitation_note text,
    response_note text,
    coordinator_user_id uuid,
    coordinator_name text,
    expected_headcount integer,
    legacy_access boolean,
    invited_at timestamptz,
    responded_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to view church invitation responses.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        i.id,
        i.invited_church_id,
        invited.name,
        invited.logo_url,
        i.status,
        i.invitation_note,
        i.response_note,
        i.coordinator_user_id,
        coordinator.full_name,
        i.expected_headcount,
        i.legacy_access,
        i.invited_at,
        i.responded_at
    FROM public.event_church_invitations AS i
    JOIN public.churches AS invited
      ON invited.id = i.invited_church_id
    LEFT JOIN public.profiles AS coordinator
      ON coordinator.id = i.coordinator_user_id
    WHERE i.event_id = p_event_id
    ORDER BY
        CASE i.status WHEN 'pending' THEN 0 WHEN 'accepted' THEN 1 WHEN 'declined' THEN 2 ELSE 3 END,
        invited.name;
END;
$function$;

ALTER FUNCTION public.get_event_church_invitations(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_church_invitations(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_church_invitations(uuid)
    TO authenticated;

-- The invited Church Admin sees only invitations addressed to the selected
-- church. Super Admin may inspect a church by explicitly selecting it.
CREATE OR REPLACE FUNCTION public.get_my_church_event_invitations(
    p_church_id uuid
)
RETURNS TABLE (
    invitation_id uuid,
    event_id uuid,
    event_title text,
    event_date timestamptz,
    event_location text,
    host_church_id uuid,
    host_church_name text,
    host_church_logo_url text,
    status text,
    invitation_note text,
    response_note text,
    coordinator_user_id uuid,
    coordinator_name text,
    expected_headcount integer,
    legacy_access boolean,
    invited_at timestamptz,
    responded_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'Only the invited church administration can view this invitation inbox.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        i.id,
        e.id,
        e.title,
        e.event_date,
        e.location,
        i.host_church_id,
        host.name,
        host.logo_url,
        i.status,
        i.invitation_note,
        i.response_note,
        i.coordinator_user_id,
        coordinator.full_name,
        i.expected_headcount,
        i.legacy_access,
        i.invited_at,
        i.responded_at
    FROM public.event_church_invitations AS i
    JOIN public.events AS e
      ON e.id = i.event_id
    LEFT JOIN public.churches AS host
      ON host.id = i.host_church_id
    LEFT JOIN public.profiles AS coordinator
      ON coordinator.id = i.coordinator_user_id
    WHERE i.invited_church_id = p_church_id
    ORDER BY i.invited_at DESC;
END;
$function$;

ALTER FUNCTION public.get_my_church_event_invitations(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_church_event_invitations(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_church_event_invitations(uuid)
    TO authenticated;

-- Accepting grants event visibility to the invited church. Declining records the
-- decision but does not grant event/member visibility. Coordinator must belong to
-- the invited church and be an active, unblocked member.
CREATE OR REPLACE FUNCTION public.respond_to_event_church_invitation(
    p_invitation_id uuid,
    p_decision text,
    p_response_note text DEFAULT NULL,
    p_coordinator_user_id uuid DEFAULT NULL,
    p_expected_headcount integer DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_invitation public.event_church_invitations%ROWTYPE;
    v_invitation_event_id uuid;
    v_event_title text;
    v_invited_church_name text;
    v_host_church_name text;
    v_actor uuid := auth.uid();
BEGIN
    IF p_decision IS NULL OR p_decision NOT IN ('accepted', 'declined') THEN
        RAISE EXCEPTION 'Choose Accept or Decline.'
            USING ERRCODE = '22023';
    END IF;

    IF p_response_note IS NOT NULL AND pg_catalog.char_length(pg_catalog.btrim(p_response_note)) > 2000 THEN
        RAISE EXCEPTION 'Response note cannot exceed 2,000 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF p_expected_headcount IS NOT NULL
       AND p_expected_headcount NOT BETWEEN 0 AND 50000 THEN
        RAISE EXCEPTION 'Expected headcount must be between 0 and 50,000.'
            USING ERRCODE = '22023';
    END IF;

    -- Match invite_church_to_event's lock order (event, then invitation).
    -- This avoids deadlocks when a host re-invites while the church responds.
    SELECT i.event_id
      INTO v_invitation_event_id
      FROM public.event_church_invitations AS i
     WHERE i.id = p_invitation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church invitation could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM 1
      FROM public.events AS e
     WHERE e.id = v_invitation_event_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event for this church invitation could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT i.*
      INTO v_invitation
      FROM public.event_church_invitations AS i
     WHERE i.id = p_invitation_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church invitation could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Response authority belongs to the invited church itself.
    -- Platform administrators retain read-only oversight and cannot decide for it.
    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS actor
        JOIN public.churches AS actor_church
          ON actor_church.id = actor.church_id
        WHERE actor.id = auth.uid()
          AND actor.church_id = v_invitation.invited_church_id
          AND actor.role = 'church_admin'
          AND actor.status = 'active'
          AND COALESCE(actor.is_blocked, false) = false
          AND actor_church.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'Only an active Church Admin of the invited church may respond.'
            USING ERRCODE = '42501';
    END IF;

    IF v_invitation.status <> 'pending' THEN
        RAISE EXCEPTION 'This invitation has already been answered or is no longer active.'
            USING ERRCODE = '55000';
    END IF;

    IF p_decision = 'accepted' THEN
        IF p_coordinator_user_id IS NULL THEN
            RAISE EXCEPTION 'Assign an event coordinator before accepting.'
                USING ERRCODE = '22023';
        END IF;

        IF p_expected_headcount IS NULL OR p_expected_headcount < 1 THEN
            RAISE EXCEPTION 'Enter the expected number of participants before accepting.'
                USING ERRCODE = '22023';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.profiles AS coordinator
            WHERE coordinator.id = p_coordinator_user_id
              AND coordinator.church_id = v_invitation.invited_church_id
              AND coordinator.status = 'active'
              AND COALESCE(coordinator.is_blocked, false) = false
        ) THEN
            RAISE EXCEPTION 'Choose an active, unblocked member of the invited church as coordinator.'
                USING ERRCODE = '42501';
        END IF;

        UPDATE public.events AS e
           SET invited_church_ids = CASE
               WHEN COALESCE(e.invited_church_ids, ARRAY[]::uuid[]) @> ARRAY[v_invitation.invited_church_id]
                   THEN COALESCE(e.invited_church_ids, ARRAY[]::uuid[])
               ELSE pg_catalog.array_append(
                   COALESCE(e.invited_church_ids, ARRAY[]::uuid[]),
                   v_invitation.invited_church_id
               )
           END
         WHERE e.id = v_invitation.event_id;
    END IF;

    UPDATE public.event_church_invitations
       SET status = p_decision,
           response_note = NULLIF(pg_catalog.btrim(p_response_note), ''),
           coordinator_user_id = CASE WHEN p_decision = 'accepted' THEN p_coordinator_user_id ELSE NULL END,
           expected_headcount = CASE WHEN p_decision = 'accepted' THEN p_expected_headcount ELSE NULL END,
           responded_by = v_actor,
           responded_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_invitation_id;

    INSERT INTO public.event_church_invitation_activity (
        invitation_id, event_id, host_church_id, invited_church_id,
        actor_user_id, action, old_status, new_status,
        details
    )
    VALUES (
        v_invitation.id, v_invitation.event_id, v_invitation.host_church_id,
        v_invitation.invited_church_id, v_actor, p_decision,
        'pending', p_decision,
        pg_catalog.jsonb_build_object(
            'response_note', NULLIF(pg_catalog.btrim(p_response_note), ''),
            'coordinator_user_id', CASE WHEN p_decision = 'accepted' THEN p_coordinator_user_id ELSE NULL END,
            'expected_headcount', CASE WHEN p_decision = 'accepted' THEN p_expected_headcount ELSE NULL END
        )
    );

    SELECT e.title, invited.name, host.name
      INTO v_event_title, v_invited_church_name, v_host_church_name
      FROM public.events AS e
      JOIN public.churches AS invited
        ON invited.id = v_invitation.invited_church_id
      LEFT JOIN public.churches AS host
        ON host.id = v_invitation.host_church_id
     WHERE e.id = v_invitation.event_id;

    IF v_invitation.host_church_id IS NOT NULL THEN
        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, actor_id, church_id, link
        )
        SELECT
            p.id,
            CASE WHEN p_decision = 'accepted' THEN 'Church event invitation accepted' ELSE 'Church event invitation declined' END,
            COALESCE(v_invited_church_name, 'The invited church') ||
                CASE WHEN p_decision = 'accepted'
                    THEN ' accepted the invitation to "' || COALESCE(v_event_title, 'the event') ||
                         '" and expects ' || p_expected_headcount::text || ' participant(s).'
                    ELSE ' declined the invitation to "' || COALESCE(v_event_title, 'the event') || '".'
                END,
            false,
            'event_invitation_response',
            v_actor,
            v_invitation.host_church_id,
            '/admin.html?tab=registrations'
        FROM public.profiles AS p
        WHERE p.church_id = v_invitation.host_church_id
          AND p.role = 'church_admin'
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'invitation_id', v_invitation.id,
        'status', p_decision,
        'event_access_granted', (p_decision = 'accepted')
    );
END;
$function$;

ALTER FUNCTION public.respond_to_event_church_invitation(uuid, text, text, uuid, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.respond_to_event_church_invitation(uuid, text, text, uuid, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.respond_to_event_church_invitation(uuid, text, text, uuid, integer)
    TO authenticated;

-- Do not offer the host church itself or churches already pending/accepted.
-- Declined/withdrawn churches may be invited again, preserving their activity history.
CREATE OR REPLACE FUNCTION public.get_event_invitable_churches(
    p_event_id uuid
)
RETURNS TABLE (id uuid, name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_host_church_id uuid;
BEGIN
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to invite churches.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(e.church_id, e.host_church_id)
      INTO v_host_church_id
      FROM public.events AS e
     WHERE e.id = p_event_id;

    RETURN QUERY
    SELECT cd.id, cd.name
    FROM public.church_directory AS cd
    WHERE cd.id IS DISTINCT FROM v_host_church_id
      AND NOT EXISTS (
          SELECT 1
          FROM public.event_church_invitations AS i
          WHERE i.event_id = p_event_id
            AND i.invited_church_id = cd.id
            AND i.status IN ('pending', 'accepted')
      )
    ORDER BY cd.name;
END;
$function$;

ALTER FUNCTION public.get_event_invitable_churches(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_invitable_churches(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_invitable_churches(uuid)
    TO authenticated;


CREATE OR REPLACE FUNCTION public.get_church_event_coordinator_candidates(
    p_church_id uuid
)
RETURNS TABLE (profile_id uuid, full_name text, role text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL
       OR NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'You are not authorised to select an event coordinator for this church.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, COALESCE(p.full_name, p.username, p.display_name, 'Church member')::text, p.role::text
    FROM public.profiles AS p
    WHERE p.church_id = p_church_id
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false
      AND NOT public.is_platform_admin(p.id)
    ORDER BY p.full_name NULLS LAST, p.id;
END;
$function$;

ALTER FUNCTION public.get_church_event_coordinator_candidates(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_event_coordinator_candidates(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_event_coordinator_candidates(uuid)
    TO authenticated;

COMMIT;
