-- BelieversMeet Platform UX / workflow upgrades.
-- Group leader chat participation, long-lived own-message editing,
-- assignment-scoped visitor-worker verification and expired volunteer protection.
-- This migration is source-only until separately approved for BelieversMeet-Staging.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.messages') IS NULL
       OR to_regclass('public.groups') IS NULL
       OR to_regclass('public.group_members') IS NULL
       OR to_regclass('public.volunteer_roster') IS NULL
       OR to_regclass('public.volunteer_signups') IS NULL
       OR to_regclass('private.church_visitors') IS NULL
       OR to_regclass('private.church_visitor_assignments') IS NULL
       OR to_regclass('private.church_visitor_followup_log') IS NULL
       OR to_regclass('private.church_visitor_audit_log') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('public.is_approved_group_member(uuid)') IS NULL
       OR to_regprocedure('private.can_manage_group_membership(uuid)') IS NULL
       OR to_regprocedure('public.can_manage_church_content(uuid)') IS NULL
       OR to_regprocedure('private.can_manage_church_visitors(uuid)') IS NULL
       OR to_regprocedure('public.is_platform_admin(uuid)') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL THEN
        RAISE EXCEPTION 'Platform UX workflow preflight failed: one or more prerequisite objects are missing.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN
        RAISE EXCEPTION 'Platform UX workflow preflight failed: required Supabase API roles are missing.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. GROUP CHAT: appointed leaders may participate, but do not gain management.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_access_group_chat(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND p_group_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.groups AS group_row
            INNER JOIN public.churches AS church
                ON church.id = group_row.church_id
               AND church.status = 'approved'
            INNER JOIN public.profiles AS profile
                ON profile.id = auth.uid()
               AND profile.church_id = group_row.church_id
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
            WHERE group_row.id = p_group_id
              AND private.church_has_subscription_entitlement(
                    group_row.church_id,
                    pg_catalog.statement_timestamp()
              )
              AND (
                    public.is_approved_group_member(p_group_id)
                    OR group_row.leader_user_id = auth.uid()
                    OR group_row.group_admin_user_id = auth.uid()
                    OR group_row.created_by = auth.uid()
                    OR private.can_manage_group_membership(p_group_id)
                    OR public.can_manage_church_content(group_row.church_id)
              )
       );
$function$;

ALTER FUNCTION private.can_access_group_chat(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_group_chat(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_access_group_chat(uuid)
TO authenticated;

COMMENT ON FUNCTION private.can_access_group_chat(uuid) IS
'Authorizes chat participation only for approved group members, the appointed group leader/admin/creator, or a church content manager. It grants no group editing or membership-management rights.';

-- Keep the existing member roster shape, identity controls and participant set;
-- the only change is that the appointed leader is a valid chat participant.
CREATE OR REPLACE FUNCTION public.get_group_member_roster_v2(p_group_id uuid)
RETURNS TABLE(
    user_id uuid,
    full_name text,
    display_name text,
    avatar_url text,
    chat_avatar_path text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT group_row.church_id
      INTO v_church_id
      FROM public.groups AS group_row
      JOIN public.churches AS church
        ON church.id = group_row.church_id
       AND church.status = 'approved'
     WHERE group_row.id = p_group_id;

    IF auth.uid() IS NULL
       OR v_church_id IS NULL
       OR NOT private.can_access_group_chat(p_group_id) THEN
        RAISE EXCEPTION 'You are not authorized to view this group roster.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH group_people AS (
        SELECT group_member.user_id
        FROM public.group_members AS group_member
        WHERE group_member.group_id = p_group_id
          AND group_member.status = 'approved'

        UNION

        SELECT appointed.user_id
        FROM public.groups AS group_row
        CROSS JOIN LATERAL (
            VALUES
                (group_row.created_by),
                (group_row.leader_user_id),
                (group_row.group_admin_user_id)
        ) AS appointed(user_id)
        WHERE group_row.id = p_group_id
          AND appointed.user_id IS NOT NULL
    )
    SELECT
        profile.id,
        CASE
            WHEN profile.role = 'church_admin'
                THEN COALESCE(chat_identity.display_name, 'Church Admin')
            ELSE COALESCE(
                chat_identity.display_name,
                NULLIF(profile.display_name, ''),
                NULLIF(profile.full_name, ''),
                'Group Member'
            )
        END AS full_name,
        CASE
            WHEN profile.role = 'church_admin'
                THEN COALESCE(chat_identity.display_name, 'Church Admin')
            ELSE COALESCE(
                chat_identity.display_name,
                NULLIF(profile.display_name, ''),
                NULLIF(profile.full_name, ''),
                'Group Member'
            )
        END AS display_name,
        CASE
            WHEN profile.role = 'church_admin' OR chat_identity.avatar_path IS NOT NULL
                THEN NULL
            ELSE profile.avatar_url
        END AS avatar_url,
        chat_identity.avatar_path AS chat_avatar_path,
        profile.role
    FROM group_people
    INNER JOIN public.profiles AS profile
        ON profile.id = group_people.user_id
    LEFT JOIN private.chat_identities AS chat_identity
        ON chat_identity.user_id = profile.id
    WHERE profile.church_id = v_church_id
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) = false
    ORDER BY
        CASE WHEN profile.role = 'church_admin' THEN 0 ELSE 1 END,
        COALESCE(chat_identity.display_name, profile.display_name, profile.full_name);
END;
$function$;

ALTER FUNCTION public.get_group_member_roster_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_group_member_roster_v2(uuid)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION private.can_reply_to_group_message(
    p_parent_message_id uuid,
    p_group_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_parent_message_id IS NOT NULL
       AND p_group_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND private.can_access_group_chat(p_group_id)
       AND EXISTS (
            SELECT 1
            FROM public.messages AS parent_message
            WHERE parent_message.id = p_parent_message_id
              AND parent_message.group_id = p_group_id
       );
$function$;

ALTER FUNCTION private.can_reply_to_group_message(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_reply_to_group_message(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_reply_to_group_message(uuid, uuid)
TO authenticated;

DROP POLICY IF EXISTS group_messages_select_members ON public.messages;
DROP POLICY IF EXISTS group_messages_select_chat_participants ON public.messages;
CREATE POLICY group_messages_select_chat_participants
ON public.messages
FOR SELECT
TO authenticated
USING (
    group_id IS NOT NULL
    AND private.can_access_group_chat(group_id)
);

DROP POLICY IF EXISTS group_messages_insert_church_admins ON public.messages;
DROP POLICY IF EXISTS group_messages_insert_members ON public.messages;
DROP POLICY IF EXISTS group_messages_insert_chat_participants ON public.messages;
CREATE POLICY group_messages_insert_chat_participants
ON public.messages
FOR INSERT
TO authenticated
WITH CHECK (
    group_id IS NOT NULL
    AND sender_id = (SELECT auth.uid())
    AND receiver_id IS NULL
    AND recipient_id IS NULL
    AND NULLIF(pg_catalog.btrim(content), '') IS NOT NULL
    AND private.can_access_group_chat(group_id)
    AND (
        reply_to_message_id IS NULL
        OR private.can_reply_to_group_message(reply_to_message_id, group_id)
    )
);

-- ---------------------------------------------------------------------------
-- 2. CHAT: edit own plain-text messages with no arbitrary 10-minute cutoff.
--    Voice and file payloads stay immutable; finance inquiries stay immutable.
-- ---------------------------------------------------------------------------

ALTER TABLE public.messages
    ADD COLUMN IF NOT EXISTS edited_at timestamptz;

CREATE OR REPLACE FUNCTION public.edit_my_message(
    p_message_id uuid,
    p_new_content text
)
RETURNS TABLE(
    id uuid,
    content text,
    edited_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_message public.messages%ROWTYPE;
    v_content text := pg_catalog.btrim(COALESCE(p_new_content, ''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to edit a message.'
            USING ERRCODE = '42501';
    END IF;

    IF p_message_id IS NULL
       OR pg_catalog.length(v_content) < 1
       OR pg_catalog.length(v_content) > 5000 THEN
        RAISE EXCEPTION 'Enter a message between 1 and 5,000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT message.*
      INTO v_message
      FROM public.messages AS message
     WHERE message.id = p_message_id
       AND message.sender_id = v_actor
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only your own message can be edited.'
            USING ERRCODE = '42501';
    END IF;

    IF v_message.content LIKE 'BMVOICE1:%'
       OR v_message.content LIKE 'BMATTACH1:%' THEN
        RAISE EXCEPTION 'Voice messages and file attachments cannot be edited. Send a new message instead.'
            USING ERRCODE = '22023';
    END IF;

    IF COALESCE(v_message.department, 'general') <> 'general' THEN
        RAISE EXCEPTION 'Messages in protected finance inquiries cannot be edited.'
            USING ERRCODE = '42501';
    END IF;

    IF v_message.group_id IS NOT NULL THEN
        IF NOT private.can_access_group_chat(v_message.group_id) THEN
            RAISE EXCEPTION 'You no longer have access to this group conversation.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        IF COALESCE(v_message.receiver_id, v_message.recipient_id) IS NULL
           OR NOT public.can_access_direct_message(
                v_message.sender_id,
                COALESCE(v_message.receiver_id, v_message.recipient_id)
           ) THEN
            RAISE EXCEPTION 'You are no longer authorized to edit this direct message.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN QUERY
    UPDATE public.messages AS message
       SET content = v_content,
           edited_at = pg_catalog.clock_timestamp()
     WHERE message.id = p_message_id
       AND message.sender_id = v_actor
    RETURNING message.id, message.content, message.edited_at;
END;
$function$;

ALTER FUNCTION public.edit_my_message(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.edit_my_message(uuid, text)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.edit_my_message(uuid, text)
TO authenticated;

COMMENT ON FUNCTION public.edit_my_message(uuid, text) IS
'Edits a caller-owned plain-text general direct/group message. There is no arbitrary delivery-time cutoff. Voice/file payloads and protected finance inquiries are immutable.';

-- ---------------------------------------------------------------------------
-- 3. VOLUNTEER: an expired event/serving date cannot receive new signups.
-- ---------------------------------------------------------------------------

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
          AND roster.church_id IS NOT NULL
          AND public.is_approved_public_church(roster.church_id)
          AND (
              roster.event_date IS NULL
              OR roster.event_date >= (
                    pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
                 )::date
          )
    )
);

-- ---------------------------------------------------------------------------
-- 4. VISITORS: church-admin assignment can verify a specific pastor/deacon/usher
--    for that assignment without changing their global profiles.is_verified flag.
-- ---------------------------------------------------------------------------

ALTER TABLE private.church_visitor_assignments
    ADD COLUMN IF NOT EXISTS worker_verified_at timestamptz,
    ADD COLUMN IF NOT EXISTS worker_verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS worker_verification_method text;

ALTER TABLE private.church_visitor_assignments
    DROP CONSTRAINT IF EXISTS church_visitor_assignment_worker_verification_method_chk;
ALTER TABLE private.church_visitor_assignments
    ADD CONSTRAINT church_visitor_assignment_worker_verification_method_chk
    CHECK (
        worker_verification_method IS NULL
        OR worker_verification_method IN ('church_admin_assignment')
    );

CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor(p_visitor_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_visitor_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.church_visitors AS visitor
              JOIN public.churches AS church
                ON church.id = visitor.church_id
              JOIN public.profiles AS profile
                ON profile.id = auth.uid()
               AND profile.church_id = visitor.church_id
              JOIN private.church_visitor_assignments AS assignment
                ON assignment.church_id = visitor.church_id
               AND assignment.visitor_id = visitor.id
               AND assignment.assigned_profile_id = profile.id
               AND assignment.status = 'active'
             WHERE visitor.id = p_visitor_id
               AND visitor.consent_withdrawn_at IS NULL
               AND visitor.retention_anonymized_at IS NULL
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
               AND profile.role NOT IN ('super_admin', 'super-admin')
               AND NOT public.is_platform_admin(profile.id)
               AND church.status = 'approved'
               AND private.church_has_subscription_entitlement(
                    visitor.church_id,
                    pg_catalog.statement_timestamp()
               )
               AND (
                    profile.is_verified IS TRUE
                    OR (
                        profile.role IN ('pastor', 'deacon', 'usher')
                        AND assignment.worker_verified_at IS NOT NULL
                        AND assignment.worker_verified_by IS NOT NULL
                        AND assignment.worker_verification_method = 'church_admin_assignment'
                    )
               )
       );
$function$;

ALTER FUNCTION private.can_access_assigned_church_visitor(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_assigned_church_visitor(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_access_assigned_church_visitor(uuid)
TO authenticated;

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
              JOIN public.churches AS church
                ON church.id = profile.church_id
             WHERE profile.id = auth.uid()
               AND profile.church_id = p_church_id
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
               AND profile.role NOT IN ('super_admin', 'super-admin')
               AND NOT public.is_platform_admin(profile.id)
               AND church.status = 'approved'
               AND private.church_has_subscription_entitlement(
                    p_church_id,
                    pg_catalog.statement_timestamp()
               )
               AND (
                    profile.role = 'church_admin'
                    OR EXISTS (
                        SELECT 1
                        FROM private.church_visitor_assignments AS assignment
                        WHERE assignment.church_id = p_church_id
                          AND assignment.assigned_profile_id = profile.id
                          AND assignment.status IN ('active', 'completed', 'declined')
                          AND (
                                profile.is_verified IS TRUE
                                OR (
                                    profile.role IN ('pastor', 'deacon', 'usher')
                                    AND assignment.worker_verified_at IS NOT NULL
                                    AND assignment.worker_verified_by IS NOT NULL
                                    AND assignment.worker_verification_method = 'church_admin_assignment'
                                )
                          )
                    )
               )
       );
$function$;

ALTER FUNCTION private.can_view_my_visitor_followup_report(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_view_my_visitor_followup_report(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_view_my_visitor_followup_report(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers()
RETURNS TABLE(profile_id uuid, display_name text, role text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    SELECT profile.church_id
      INTO v_church_id
      FROM public.profiles AS profile
     WHERE profile.id = auth.uid()
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only an active Church Admin may view eligible visitor follow-up workers.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT profile.id,
           COALESCE(
                NULLIF(pg_catalog.btrim(profile.display_name), ''),
                NULLIF(pg_catalog.btrim(profile.full_name), ''),
                'Church member'
           )::text,
           profile.role::text
      FROM public.profiles AS profile
     WHERE profile.church_id = v_church_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND profile.role NOT IN ('super_admin', 'super-admin')
       AND NOT public.is_platform_admin(profile.id)
       AND (
            profile.is_verified IS TRUE
            OR profile.role IN ('pastor', 'deacon', 'usher')
       )
     ORDER BY
        CASE WHEN profile.role IN ('pastor', 'deacon', 'usher') THEN 0 ELSE 1 END,
        COALESCE(
            NULLIF(pg_catalog.btrim(profile.display_name), ''),
            NULLIF(pg_catalog.btrim(profile.full_name), ''),
            'Church member'
        ),
        profile.id;
END;
$function$;

ALTER FUNCTION public.get_church_visitor_followup_workers() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_followup_workers()
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_visitor_followup_workers()
TO authenticated;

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
    v_worker_role text;
    v_worker_is_globally_verified boolean;
    v_local_verification boolean;
BEGIN
    SELECT visitor.church_id
      INTO v_church_id
      FROM private.church_visitors AS visitor
     WHERE visitor.id = p_visitor_id
       AND visitor.consent_withdrawn_at IS NULL
       AND visitor.retention_anonymized_at IS NULL
     FOR UPDATE;

    IF v_church_id IS NULL
       OR NOT private.can_manage_church_visitors(v_church_id) THEN
        RAISE EXCEPTION 'Only the visitor-owning Church Admin may assign follow-up.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile.role, COALESCE(profile.is_verified, false)
      INTO v_worker_role, v_worker_is_globally_verified
      FROM public.profiles AS profile
     WHERE profile.id = p_assigned_profile_id
       AND profile.church_id = v_church_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND profile.role NOT IN ('super_admin', 'super-admin')
       AND NOT public.is_platform_admin(profile.id);

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The follow-up worker must be an active, unblocked member of this church.'
            USING ERRCODE = '42501';
    END IF;

    v_local_verification := v_worker_is_globally_verified IS FALSE
        AND v_worker_role IN ('pastor', 'deacon', 'usher');

    IF v_worker_is_globally_verified IS FALSE AND NOT v_local_verification THEN
        RAISE EXCEPTION 'This profile must be globally verified or hold a Church Admin-assignable Pastor, Deacon or Usher role.'
            USING ERRCODE = '42501';
    END IF;

    IF p_due_at IS NOT NULL AND (
        p_due_at <= pg_catalog.clock_timestamp()
        OR p_due_at > pg_catalog.clock_timestamp() + INTERVAL '365 days'
    ) THEN
        RAISE EXCEPTION 'The follow-up date must be in the future and within 365 days.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.assigned_profile_id
      INTO v_previous_profile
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
            church_id, visitor_id, actor_profile_id, action_type, operational_note
        )
        VALUES (v_church_id, p_visitor_id, v_actor, 'reassigned', NULL);
    END IF;

    INSERT INTO private.church_visitor_assignments (
        church_id,
        visitor_id,
        assigned_profile_id,
        assigned_by,
        due_at,
        worker_verified_at,
        worker_verified_by,
        worker_verification_method
    )
    VALUES (
        v_church_id,
        p_visitor_id,
        p_assigned_profile_id,
        v_actor,
        p_due_at,
        CASE WHEN v_local_verification THEN pg_catalog.clock_timestamp() ELSE NULL END,
        CASE WHEN v_local_verification THEN v_actor ELSE NULL END,
        CASE WHEN v_local_verification THEN 'church_admin_assignment' ELSE NULL END
    )
    RETURNING id INTO v_assignment_id;

    INSERT INTO private.church_visitor_followup_log (
        church_id, visitor_id, assignment_id, actor_profile_id, action_type, operational_note
    )
    VALUES (
        v_church_id, p_visitor_id, v_assignment_id, v_actor,
        CASE WHEN v_previous_profile IS NULL THEN 'assigned' ELSE 'reassigned' END,
        CASE WHEN v_local_verification
            THEN 'Church Admin assigned this Pastor/Deacon/Usher for this visitor follow-up.'
            ELSE NULL
        END
    );

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_church_id,
        p_visitor_id,
        v_actor,
        CASE WHEN v_previous_profile IS NULL THEN 'assignment_created' ELSE 'assignment_reassigned' END,
        pg_catalog.jsonb_build_object(
            'assigned_profile_id', p_assigned_profile_id,
            'replaced_profile_id', v_previous_profile,
            'worker_verified_for_assignment', v_local_verification,
            'worker_verification_method', CASE WHEN v_local_verification THEN 'church_admin_assignment' ELSE 'global_profile_verification' END
        )
    );

    RETURN v_assignment_id;
END;
$function$;

ALTER FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.assign_church_visitor(uuid, uuid, timestamptz)
TO authenticated;


-- ---------------------------------------------------------------------------
-- 5. BELIEVERSMEET AI: server-side daily quota; no private chat/account records.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS private.believersmeet_ai_usage (
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    usage_date date NOT NULL,
    request_count integer NOT NULL DEFAULT 0 CHECK (request_count BETWEEN 0 AND 25),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    PRIMARY KEY (user_id, usage_date)
);

ALTER TABLE private.believersmeet_ai_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.believersmeet_ai_usage FORCE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.believersmeet_ai_usage
FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.believersmeet_ai_usage IS
'Daily per-user BelieversMeet AI request budget. No prompt text or generated answer is stored here.';

CREATE OR REPLACE FUNCTION public.consume_believersmeet_ai_quota()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_usage_date date := (pg_catalog.statement_timestamp() AT TIME ZONE 'UTC')::date;
    v_request_count integer;
    v_allowed boolean := false;
BEGIN
    IF v_user_id IS NULL OR NOT EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        WHERE profile.id = v_user_id
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'An active BelieversMeet account is required to use the AI assistant.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.believersmeet_ai_usage AS existing_usage (
        user_id, usage_date, request_count
    )
    VALUES (v_user_id, v_usage_date, 1)
    ON CONFLICT (user_id, usage_date)
    DO UPDATE SET
        request_count = existing_usage.request_count + 1,
        updated_at = pg_catalog.clock_timestamp()
    WHERE existing_usage.request_count < 25
    RETURNING request_count INTO v_request_count;

    IF v_request_count IS NOT NULL THEN
        v_allowed := true;
    ELSE
        SELECT usage.request_count
          INTO v_request_count
          FROM private.believersmeet_ai_usage AS usage
         WHERE usage.user_id = v_user_id
           AND usage.usage_date = v_usage_date;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'allowed', v_allowed,
        'remaining', GREATEST(0, 25 - COALESCE(v_request_count, 0)),
        'daily_limit', 25,
        'reset_at', ((v_usage_date + 1)::timestamp AT TIME ZONE 'UTC')
    );
END;
$function$;

ALTER FUNCTION public.consume_believersmeet_ai_quota() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.consume_believersmeet_ai_quota()
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.consume_believersmeet_ai_quota()
TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
