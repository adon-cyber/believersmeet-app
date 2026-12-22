-- BelieversMeet role access and ministry operations hardening.
-- This migration is source-only until separately approved for Staging.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.groups') IS NULL
       OR to_regclass('public.group_members') IS NULL
       OR to_regclass('public.messages') IS NULL
       OR to_regclass('public.notifications') IS NULL
       OR to_regclass('public.volunteer_roster') IS NULL
       OR to_regclass('public.volunteer_signups') IS NULL
       OR to_regclass('public.church_volunteer_roster') IS NULL
       OR to_regclass('private.church_visitors') IS NULL
       OR to_regclass('private.church_visitor_assignments') IS NULL
       OR to_regclass('private.church_visitor_followup_log') IS NULL
       OR to_regclass('private.church_visitor_audit_log') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('public.can_manage_church_content(uuid)') IS NULL
       OR to_regprocedure('public.is_platform_admin(uuid)') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL
       OR to_regprocedure('private.can_manage_church_visitors(uuid)') IS NULL
       OR to_regprocedure('private.can_access_chat_voice_direct_message(uuid,uuid,text)') IS NULL
       OR to_regclass('storage.objects') IS NULL THEN
        RAISE EXCEPTION 'Role/ministry operations preflight failed: a required base object or helper is missing.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Group chat access: an appointed leader, creator or group admin can enter
--    their own approved church group without being added as an ordinary member.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.can_access_group_chat(
    p_group_id uuid
)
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
              FROM public.groups AS group_record
              JOIN public.churches AS church
                ON church.id = group_record.church_id
               AND church.status = 'approved'
              JOIN public.profiles AS actor
                ON actor.id = auth.uid()
               AND actor.church_id = group_record.church_id
             WHERE group_record.id = p_group_id
               AND actor.status = 'active'
               AND COALESCE(actor.is_blocked, false) IS FALSE
               AND private.church_has_subscription_entitlement(
                    group_record.church_id,
                    pg_catalog.statement_timestamp()
               )
               AND (
                    EXISTS (
                        SELECT 1
                          FROM public.group_members AS membership
                         WHERE membership.group_id = group_record.id
                           AND membership.user_id = actor.id
                           AND membership.status = 'approved'
                    )
                    OR actor.id IN (
                        group_record.created_by,
                        group_record.leader_user_id,
                        group_record.group_admin_user_id
                    )
                    OR public.can_manage_church_content(group_record.church_id)
               )
       );
$function$;

ALTER FUNCTION public.can_access_group_chat(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_access_group_chat(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_group_chat(uuid)
    TO authenticated;

COMMENT ON FUNCTION public.can_access_group_chat(uuid) IS
'Authorizes approved members and the designated creator, group leader, group admin or church manager to enter a church-owned group chat. Leadership access is scoped to the same active, unblocked church profile, approved church and active subscription entitlement.';

-- Keep the existing curated identity roster, but use the same group-chat access
-- rule as message and attachment policies.
CREATE OR REPLACE FUNCTION public.get_group_member_roster_v2(
    p_group_id uuid
)
RETURNS TABLE (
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
    SELECT group_record.church_id
      INTO v_church_id
      FROM public.groups AS group_record
      JOIN public.churches AS church
        ON church.id = group_record.church_id
       AND church.status = 'approved'
     WHERE group_record.id = p_group_id;

    IF auth.uid() IS NULL
       OR v_church_id IS NULL
       OR NOT public.can_access_group_chat(p_group_id) THEN
        RAISE EXCEPTION 'You are not authorized to view this group roster.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH group_people AS (
        SELECT membership.user_id
          FROM public.group_members AS membership
         WHERE membership.group_id = p_group_id
           AND membership.status = 'approved'
        UNION
        SELECT designated.user_id
          FROM public.groups AS group_record
          CROSS JOIN LATERAL (
              VALUES
                  (group_record.created_by),
                  (group_record.leader_user_id),
                  (group_record.group_admin_user_id)
          ) AS designated(user_id)
         WHERE group_record.id = p_group_id
           AND designated.user_id IS NOT NULL
    )
    SELECT
        profile.id,
        CASE
            WHEN profile.role = 'church_admin'
                THEN COALESCE(identity.display_name, 'Church Admin')
            ELSE COALESCE(
                identity.display_name,
                NULLIF(profile.display_name, ''),
                NULLIF(profile.full_name, ''),
                'Group Member'
            )
        END AS full_name,
        CASE
            WHEN profile.role = 'church_admin'
                THEN COALESCE(identity.display_name, 'Church Admin')
            ELSE COALESCE(
                identity.display_name,
                NULLIF(profile.display_name, ''),
                NULLIF(profile.full_name, ''),
                'Group Member'
            )
        END AS display_name,
        CASE
            WHEN profile.role = 'church_admin' OR identity.avatar_path IS NOT NULL
                THEN NULL
            ELSE profile.avatar_url
        END AS avatar_url,
        identity.avatar_path AS chat_avatar_path,
        profile.role
    FROM group_people AS people
    INNER JOIN public.profiles AS profile
        ON profile.id = people.user_id
    LEFT JOIN private.chat_identities AS identity
        ON identity.user_id = profile.id
    WHERE profile.church_id = v_church_id
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) IS FALSE
    ORDER BY
        CASE WHEN profile.role = 'church_admin' THEN 0 ELSE 1 END,
        COALESCE(identity.display_name, profile.display_name, profile.full_name);
END;
$function$;

ALTER FUNCTION public.get_group_member_roster_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_group_member_roster_v2(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid)
    TO authenticated;

-- Group message rows must use the same membership/leadership check for reads
-- and writes. Direct conversations are not affected.
DROP POLICY IF EXISTS group_messages_select_members ON public.messages;
DROP POLICY IF EXISTS group_messages_insert_members ON public.messages;
DROP POLICY IF EXISTS group_messages_insert_church_admins ON public.messages;

CREATE POLICY group_messages_select_members
ON public.messages
FOR SELECT
TO authenticated
USING (
    group_id IS NOT NULL
    AND public.can_access_group_chat(group_id)
);

CREATE POLICY group_messages_insert_members
ON public.messages
FOR INSERT
TO authenticated
WITH CHECK (
    group_id IS NOT NULL
    AND sender_id = (SELECT auth.uid())
    AND receiver_id IS NULL
    AND recipient_id IS NULL
    AND public.can_access_group_chat(group_id)
);

-- Update the group branch of existing voice and attachment policies so an
-- appointed leader can upload and listen without changing direct-message rules.
DROP POLICY IF EXISTS chat_voice_messages_read_authorized ON storage.objects;
CREATE POLICY chat_voice_messages_read_authorized
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'chat-voice-messages'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[4] IN ('general', 'finance')
            THEN private.can_access_chat_voice_direct_message(
                ((storage.foldername(name))[2])::uuid,
                ((storage.foldername(name))[3])::uuid,
                (storage.foldername(name))[4]
            )
        WHEN (storage.foldername(name))[1] = 'groups'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            THEN public.can_access_group_chat(((storage.foldername(name))[2])::uuid)
        ELSE false
    END
);

DROP POLICY IF EXISTS chat_voice_messages_upload_authorized ON storage.objects;
CREATE POLICY chat_voice_messages_upload_authorized
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'chat-voice-messages'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
         AND (storage.foldername(name))[2] = (SELECT auth.uid())::text
         AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[4] IN ('general', 'finance')
            THEN private.can_access_chat_voice_direct_message(
                ((storage.foldername(name))[2])::uuid,
                ((storage.foldername(name))[3])::uuid,
                (storage.foldername(name))[4]
            )
        WHEN (storage.foldername(name))[1] = 'groups'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[3] = (SELECT auth.uid())::text
            THEN public.can_access_group_chat(((storage.foldername(name))[2])::uuid)
        ELSE false
    END
);

DROP POLICY IF EXISTS chat_attachments_read_authorized ON storage.objects;
CREATE POLICY chat_attachments_read_authorized
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'chat-attachments'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[4] IN ('general', 'finance')
            THEN private.can_access_chat_voice_direct_message(
                ((storage.foldername(name))[2])::uuid,
                ((storage.foldername(name))[3])::uuid,
                (storage.foldername(name))[4]
            )
        WHEN (storage.foldername(name))[1] = 'groups'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            THEN public.can_access_group_chat(((storage.foldername(name))[2])::uuid)
        ELSE false
    END
);

DROP POLICY IF EXISTS chat_attachments_upload_authorized ON storage.objects;
CREATE POLICY chat_attachments_upload_authorized
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'chat-attachments'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
         AND (storage.foldername(name))[2] = (SELECT auth.uid())::text
         AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[4] IN ('general', 'finance')
            THEN private.can_access_chat_voice_direct_message(
                ((storage.foldername(name))[2])::uuid,
                ((storage.foldername(name))[3])::uuid,
                (storage.foldername(name))[4]
            )
        WHEN (storage.foldername(name))[1] = 'groups'
         AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         AND (storage.foldername(name))[3] = (SELECT auth.uid())::text
            THEN public.can_access_group_chat(((storage.foldername(name))[2])::uuid)
        ELSE false
    END
);

DROP POLICY IF EXISTS chat_identity_photos_read_authorized_groups ON storage.objects;
CREATE POLICY chat_identity_photos_read_authorized_groups
ON storage.objects
FOR SELECT
TO authenticated
USING (
    storage.objects.bucket_id = 'chat-identity-photos'
    AND (storage.foldername(storage.objects.name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND (
        (storage.foldername(storage.objects.name))[1] = (SELECT auth.uid())::text
        OR EXISTS (
            SELECT 1
            FROM public.groups AS group_record
            INNER JOIN public.churches AS church
                ON church.id = group_record.church_id
            INNER JOIN public.profiles AS owner_profile
                ON owner_profile.id = ((storage.foldername(storage.objects.name))[1])::uuid
            WHERE church.status = 'approved'
              AND owner_profile.church_id = group_record.church_id
              AND owner_profile.status = 'active'
              AND COALESCE(owner_profile.is_blocked, false) IS FALSE
              AND (
                    owner_profile.id IN (
                        group_record.created_by,
                        group_record.leader_user_id,
                        group_record.group_admin_user_id
                    )
                    OR EXISTS (
                        SELECT 1
                        FROM public.group_members AS membership
                        WHERE membership.group_id = group_record.id
                          AND membership.user_id = owner_profile.id
                          AND membership.status = 'approved'
                    )
              )
              AND public.can_access_group_chat(group_record.id)
        )
    )
);

COMMENT ON POLICY chat_voice_messages_read_authorized ON storage.objects IS
'Allows direct-conversation participants and authorized group-chat members/leaders to listen to private voice messages.';
COMMENT ON POLICY chat_voice_messages_upload_authorized ON storage.objects IS
'Allows direct-conversation participants and authorized group-chat members/leaders to upload private voice messages to their own group-chat path.';
COMMENT ON POLICY chat_attachments_read_authorized ON storage.objects IS
'Allows direct-conversation participants and authorized group-chat members/leaders to read private chat attachments.';
COMMENT ON POLICY chat_attachments_upload_authorized ON storage.objects IS
'Allows direct-conversation participants and authorized group-chat members/leaders to upload private chat attachments to their own path.';

-- Notify both approved group members and the appointed group leadership.
-- Leaders do not need a duplicate group_members row to receive group updates.
CREATE OR REPLACE FUNCTION public.create_group_message_notification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    IF NEW.group_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT group_record.church_id
      INTO v_church_id
      FROM public.groups AS group_record
      JOIN public.churches AS church
        ON church.id = group_record.church_id
       AND church.status = 'approved'
     WHERE group_record.id = NEW.group_id;

    IF v_church_id IS NULL
       OR NOT private.church_has_subscription_entitlement(
            v_church_id,
            pg_catalog.statement_timestamp()
       ) THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.notifications (
        user_id, title, message, type, is_read
    )
    SELECT DISTINCT
        recipient.id,
        'New group message',
        'There is a new message in your group.',
        'group_message',
        false
    FROM (
        SELECT membership.user_id
          FROM public.group_members AS membership
         WHERE membership.group_id = NEW.group_id
           AND membership.status = 'approved'
        UNION
        SELECT designated.user_id
          FROM public.groups AS group_record
          CROSS JOIN LATERAL (
              VALUES
                  (group_record.created_by),
                  (group_record.leader_user_id),
                  (group_record.group_admin_user_id)
          ) AS designated(user_id)
         WHERE group_record.id = NEW.group_id
           AND designated.user_id IS NOT NULL
    ) AS group_recipient
    INNER JOIN public.profiles AS recipient
        ON recipient.id = group_recipient.user_id
       AND recipient.church_id = v_church_id
       AND recipient.status = 'active'
       AND COALESCE(recipient.is_blocked, false) IS FALSE
    WHERE recipient.id <> NEW.sender_id;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.create_group_message_notification() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_group_message_notification()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS notify_group_message_members ON public.messages;
CREATE TRIGGER notify_group_message_members
AFTER INSERT ON public.messages
FOR EACH ROW
WHEN (NEW.group_id IS NOT NULL)
EXECUTE FUNCTION public.create_group_message_notification();

-- ---------------------------------------------------------------------------
-- 2. Visitor follow-up: an assigned Pastor, Deacon or Usher is trusted for this
--    church follow-up duty without changing the account-wide profiles.is_verified
--    flag. Other roles continue to require normal profile verification.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.is_church_visitor_followup_worker(
    p_profile_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_profile_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.profiles AS profile
            WHERE profile.id = p_profile_id
              AND profile.church_id = p_church_id
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND profile.role NOT IN ('super_admin', 'super-admin')
              AND NOT public.is_platform_admin(profile.id)
              AND (
                    profile.is_verified IS TRUE
                    OR profile.role IN ('pastor', 'deacon', 'usher')
              )
       );
$function$;

ALTER FUNCTION private.is_church_visitor_followup_worker(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.is_church_visitor_followup_worker(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers()
RETURNS TABLE (
    profile_id uuid,
    display_name text,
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
       AND private.is_church_visitor_followup_worker(profile.id, v_church_id)
     ORDER BY COALESCE(
                  NULLIF(pg_catalog.btrim(profile.display_name), ''),
                  NULLIF(pg_catalog.btrim(profile.full_name), ''),
                  'Church member'
              ),
              profile.id;
END;
$function$;

ALTER FUNCTION public.get_church_visitor_followup_workers() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_church_visitor_followup_workers()
    FROM PUBLIC, anon, authenticated, service_role;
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

    IF NOT private.is_church_visitor_followup_worker(p_assigned_profile_id, v_church_id) THEN
        RAISE EXCEPTION 'Assign an active, unblocked verified member or an active Pastor, Deacon or Usher of this church.'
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
            church_id, visitor_id, actor_profile_id,
            action_type, operational_note
        )
        VALUES (v_church_id, p_visitor_id, v_actor, 'reassigned', NULL);
    END IF;

    INSERT INTO private.church_visitor_assignments (
        church_id, visitor_id, assigned_profile_id, assigned_by, due_at
    )
    VALUES (
        v_church_id, p_visitor_id, p_assigned_profile_id, v_actor, p_due_at
    )
    RETURNING id INTO v_assignment_id;

    INSERT INTO private.church_visitor_followup_log (
        church_id, visitor_id, assignment_id, actor_profile_id,
        action_type
    )
    VALUES (
        v_church_id, p_visitor_id, v_assignment_id, v_actor,
        CASE WHEN v_previous_profile IS NULL THEN 'assigned' ELSE 'reassigned' END
    );

    INSERT INTO private.church_visitor_audit_log (
        church_id, visitor_id, actor_user_id, action, metadata
    )
    VALUES (
        v_church_id,
        p_visitor_id,
        v_actor,
        'assignment_created',
        pg_catalog.jsonb_build_object(
            'assigned_profile_id', p_assigned_profile_id,
            'replaced_profile_id', v_previous_profile,
            'visitor_followup_role_auto_eligible', (
                SELECT profile.role IN ('pastor', 'deacon', 'usher')
                FROM public.profiles AS profile
                WHERE profile.id = p_assigned_profile_id
            )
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

CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor(
    p_visitor_id uuid
)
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
              AND private.is_church_visitor_followup_worker(profile.id, visitor.church_id)
              AND church.status = 'approved'
              AND private.church_has_subscription_entitlement(
                    visitor.church_id,
                    pg_catalog.statement_timestamp()
              )
       );
$function$;

ALTER FUNCTION private.can_access_assigned_church_visitor(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_assigned_church_visitor(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON FUNCTION private.is_church_visitor_followup_worker(uuid, uuid) IS
'Visitor follow-up eligibility is church-scoped. Active, unblocked Pastors, Deacons and Ushers are eligible for this ministry duty without changing the account-wide Super Admin profile verification flag; other roles require normal profile verification.';

-- ---------------------------------------------------------------------------
-- 3. Volunteer slots: archive dates in the past using Kampala local date,
--    remove them from the public board, and block stale signups server-side.
-- ---------------------------------------------------------------------------

ALTER TABLE public.volunteer_roster
    ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false;

ALTER TABLE public.volunteer_roster
    ADD COLUMN IF NOT EXISTS archived_at timestamptz;

UPDATE public.volunteer_roster
   SET is_active = false,
       is_archived = true,
       archived_at = COALESCE(archived_at, pg_catalog.clock_timestamp())
 WHERE event_date IS NOT NULL
   AND event_date < (pg_catalog.clock_timestamp() AT TIME ZONE 'Africa/Kampala')::date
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

-- Reuse the existing public view and append archive metadata at the end.
CREATE OR REPLACE VIEW public.church_volunteer_roster\nWITH (security_barrier = true, security_invoker = true) AS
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

DROP POLICY IF EXISTS volunteer_roster_anon_active_select ON public.volunteer_roster;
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

DROP POLICY IF EXISTS volunteer_roster_authenticated_select ON public.volunteer_roster;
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

DROP POLICY IF EXISTS volunteer_signups_own_insert ON public.volunteer_signups;
CREATE POLICY volunteer_signups_own_insert
ON public.volunteer_signups
FOR INSERT
TO authenticated
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND slot_id IS NOT NULL
    AND (
        user_email IS NULL
        OR user_email = COALESCE((SELECT auth.jwt() ->> 'email'), '')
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

-- Run at 00:00 Africa/Kampala (21:00 UTC). The trigger and signup policy also
-- enforce the date boundary, so a missed cron run cannot reopen an expired slot.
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

        EXECUTE
            'SELECT cron.schedule($1, $2, $3)'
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
'Timestamp when the volunteer slot was archived after its event date passed.';

NOTIFY pgrst, 'reload schema';
COMMIT;
