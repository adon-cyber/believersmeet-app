-- Repair trusted message notification creation in BelieversMeet-Staging.
-- Keep notifications in the existing owner-scoped in-app inbox.
-- Browser clients cannot insert notification rows or choose arbitrary recipients.

CREATE OR REPLACE FUNCTION public.create_notification_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_recipient_id uuid := COALESCE(NEW.receiver_id, NEW.recipient_id);
    v_recipient_church_id uuid;
    v_department text := COALESCE(NULLIF(NEW.department, ''), 'general');
BEGIN
    IF NEW.group_id IS NOT NULL THEN
        RETURN NEW;
    END IF;

    IF NEW.sender_id IS NULL
       OR v_recipient_id IS NULL
       OR v_recipient_id = NEW.sender_id THEN
        RETURN NEW;
    END IF;

    SELECT p.church_id
      INTO v_recipient_church_id
      FROM public.profiles AS p
     WHERE p.id = v_recipient_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    VALUES (
        v_recipient_id,
        'New message',
        'You received a new message.',
        false,
        'message',
        NEW.sender_id,
        v_recipient_church_id,
        '/chat.html?user=' || NEW.sender_id::text
            || CASE WHEN v_department = 'finance' THEN '&department=finance' ELSE '' END
    );

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.create_notification_trigger() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_notification_trigger() FROM PUBLIC, anon, authenticated;
COMMENT ON FUNCTION public.create_notification_trigger() IS
'Creates one private in-app notification for the recipient of an authorized direct message. Called only by the messages table trigger; does not accept browser-selected recipients.';

CREATE OR REPLACE FUNCTION public.create_group_message_notification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.group_id IS NULL OR NEW.sender_id IS NULL THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, actor_id, church_id, link
    )
    SELECT DISTINCT
        recipients.user_id,
        'New group message',
        'There is a new message in your group.',
        false,
        'group_message',
        NEW.sender_id,
        g.church_id,
        '/group-chat.html?groupId=' || g.id::text
    FROM public.groups AS g
    INNER JOIN public.churches AS c
        ON c.id = g.church_id
       AND c.status = 'approved'
    CROSS JOIN LATERAL (
        SELECT candidates.user_id
        FROM (
            SELECT gm.user_id
            FROM public.group_members AS gm
            WHERE gm.group_id = g.id
              AND gm.status = 'approved'

            UNION

            SELECT designated.user_id
            FROM (
                VALUES
                    (g.created_by),
                    (g.leader_user_id),
                    (g.group_admin_user_id)
            ) AS designated(user_id)
            WHERE designated.user_id IS NOT NULL
        ) AS candidates
        INNER JOIN public.profiles AS p
            ON p.id = candidates.user_id
        WHERE p.church_id = g.church_id
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false
          AND candidates.user_id <> NEW.sender_id
    ) AS recipients
    WHERE g.id = NEW.group_id;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.create_group_message_notification() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_group_message_notification() FROM PUBLIC, anon, authenticated;
COMMENT ON FUNCTION public.create_group_message_notification() IS
'Creates private in-app group-message notifications for active, unblocked approved members plus the group creator, appointed leader and assigned group admin in the same approved church. The sender is excluded.';
