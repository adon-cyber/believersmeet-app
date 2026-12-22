-- BelieversMeet chat: unlimited-age author text edits with private immutable edit history.
-- Audio and file attachment marker payloads remain immutable.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.messages') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('private.can_access_chat_voice_direct_message(uuid,uuid,text)') IS NULL
       OR to_regprocedure('public.can_access_group_chat(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Chat edit preflight failed: required chat table or secure conversation access helper is missing.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN
        RAISE EXCEPTION 'Chat edit preflight failed: Supabase API roles are missing.';
    END IF;
END;
$preflight$;

ALTER TABLE public.messages
    ADD COLUMN IF NOT EXISTS edited_at timestamptz;

ALTER TABLE public.messages
    ADD COLUMN IF NOT EXISTS edit_count integer NOT NULL DEFAULT 0;

DO $constraints$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid='public.messages'::regclass
          AND conname='messages_edit_count_nonnegative'
    ) THEN
        ALTER TABLE public.messages
            ADD CONSTRAINT messages_edit_count_nonnegative CHECK (edit_count >= 0);
    END IF;
END;
$constraints$;

CREATE TABLE private.chat_message_edit_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    message_id uuid NOT NULL REFERENCES public.messages(id) ON DELETE CASCADE,
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    edit_number integer NOT NULL CHECK (edit_number > 0),
    previous_content text NOT NULL,
    new_content text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT chat_message_edit_audit_previous_length
        CHECK (pg_catalog.length(previous_content) BETWEEN 1 AND 5000),
    CONSTRAINT chat_message_edit_audit_new_length
        CHECK (pg_catalog.length(new_content) BETWEEN 1 AND 5000),
    CONSTRAINT chat_message_edit_audit_changed
        CHECK (previous_content IS DISTINCT FROM new_content)
);

CREATE INDEX chat_message_edit_audit_message_created_idx
    ON private.chat_message_edit_audit(message_id, created_at DESC);

ALTER TABLE private.chat_message_edit_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.chat_message_edit_audit FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.chat_message_edit_audit
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.chat_message_edit_audit IS
'Private append-only record of each text-message edit. Original and replacement text are preserved for governance and dispute review; API roles cannot read the table directly.';

CREATE OR REPLACE FUNCTION public.edit_chat_message(
    p_message_id uuid,
    p_new_content text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_status text;
    v_is_blocked boolean;
    v_message public.messages%ROWTYPE;
    v_new_content text := pg_catalog.btrim(COALESCE(p_new_content, ''));
    v_next_edit_count integer;
    v_edited_at timestamptz;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in before editing a message.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile.status, COALESCE(profile.is_blocked, false)
      INTO v_profile_status, v_is_blocked
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id;

    IF NOT FOUND
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE THEN
        RAISE EXCEPTION 'An active, unblocked account is required to edit a message.'
            USING ERRCODE = '42501';
    END IF;

    IF p_message_id IS NULL
       OR pg_catalog.length(v_new_content) NOT BETWEEN 1 AND 5000
       OR v_new_content ~ '[[:cntrl:]]{1,}'
          AND pg_catalog.length(v_new_content) > 5000
       OR pg_catalog.upper(v_new_content) LIKE 'BMVOICE1:%'
       OR pg_catalog.upper(v_new_content) LIKE 'BMATTACH1:%' THEN
        RAISE EXCEPTION 'Enter a text message between 1 and 5,000 characters. Voice messages and file attachments cannot be edited.'
            USING ERRCODE = '22023';
    END IF;

    SELECT message.*
      INTO v_message
      FROM public.messages AS message
     WHERE message.id = p_message_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Message not found or no longer available.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_message.sender_id IS DISTINCT FROM v_actor_id THEN
        RAISE EXCEPTION 'You can edit only messages that you sent.'
            USING ERRCODE = '42501';
    END IF;

    IF pg_catalog.upper(pg_catalog.ltrim(COALESCE(v_message.content, ''))) LIKE 'BMVOICE1:%'
       OR pg_catalog.upper(pg_catalog.ltrim(COALESCE(v_message.content, ''))) LIKE 'BMATTACH1:%' THEN
        RAISE EXCEPTION 'Voice messages and file attachments cannot be edited.'
            USING ERRCODE = '22023';
    END IF;

    IF v_new_content IS NOT DISTINCT FROM pg_catalog.btrim(v_message.content) THEN
        RETURN pg_catalog.jsonb_build_object(
            'message_id', v_message.id,
            'content', v_message.content,
            'edited_at', v_message.edited_at,
            'edit_count', COALESCE(v_message.edit_count, 0),
            'unchanged', true
        );
    END IF;

    IF v_message.group_id IS NULL THEN
        IF v_message.receiver_id IS NULL
           OR NOT private.can_access_chat_voice_direct_message(
                v_message.sender_id,
                v_message.receiver_id,
                COALESCE(v_message.department, 'general')
           ) THEN
            RAISE EXCEPTION 'This direct conversation is no longer available for editing.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        IF NOT public.can_access_group_chat(v_message.group_id) THEN
            RAISE EXCEPTION 'This group conversation is no longer available for editing.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    v_next_edit_count := COALESCE(v_message.edit_count, 0) + 1;
    v_edited_at := pg_catalog.clock_timestamp();

    INSERT INTO private.chat_message_edit_audit (
        message_id,
        actor_user_id,
        edit_number,
        previous_content,
        new_content,
        created_at
    )
    VALUES (
        v_message.id,
        v_actor_id,
        v_next_edit_count,
        v_message.content,
        v_new_content,
        v_edited_at
    );

    UPDATE public.messages
       SET content = v_new_content,
           edited_at = v_edited_at,
           edit_count = v_next_edit_count
     WHERE id = v_message.id;

    RETURN pg_catalog.jsonb_build_object(
        'message_id', v_message.id,
        'content', v_new_content,
        'edited_at', v_edited_at,
        'edit_count', v_next_edit_count,
        'unchanged', false
    );
END;
$function$;

ALTER FUNCTION public.edit_chat_message(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.edit_chat_message(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.edit_chat_message(uuid, text)
    TO authenticated;

COMMENT ON FUNCTION public.edit_chat_message(uuid, text) IS
'Allows an active message author to edit their own plain-text message at any age. Direct edits are checked through the current direct-chat/department policy; group edits use the secure group-chat access helper. Voice and file-attachment markers are never editable. Each change is recorded in a private edit audit table.';

NOTIFY pgrst, 'reload schema';
COMMIT;
