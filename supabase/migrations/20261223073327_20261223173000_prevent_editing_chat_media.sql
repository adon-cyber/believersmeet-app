-- Harden message editing so stored voice notes and attachments cannot be
-- converted into plain text, even if a caller bypasses the browser UI.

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
    v_actor_id uuid := auth.uid();
    v_new_content text := NULLIF(pg_catalog.btrim(COALESCE(p_new_content,'')),'');
    v_message public.messages%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to edit a message.'
            USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles p
         WHERE p.id=v_actor_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
    ) THEN
        RAISE EXCEPTION 'An active, unblocked account is required to edit a message.'
            USING ERRCODE='42501';
    END IF;

    IF p_message_id IS NULL THEN
        RAISE EXCEPTION 'Choose a message to edit.'
            USING ERRCODE='22023';
    END IF;

    IF v_new_content IS NULL
       OR pg_catalog.length(v_new_content)>5000 THEN
        RAISE EXCEPTION 'Enter a message between 1 and 5,000 characters.'
            USING ERRCODE='22023';
    END IF;

    IF pg_catalog.left(v_new_content,pg_catalog.char_length('BMVOICE1:'))='BMVOICE1:'
       OR pg_catalog.left(v_new_content,pg_catalog.char_length('BMATTACH1:'))='BMATTACH1:' THEN
        RAISE EXCEPTION 'Voice messages and attachments cannot be edited as text.'
            USING ERRCODE='22023';
    END IF;

    SELECT m.*
      INTO v_message
      FROM public.messages m
     WHERE m.id=p_message_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The message could not be found.'
            USING ERRCODE='P0002';
    END IF;

    IF v_message.sender_id IS DISTINCT FROM v_actor_id THEN
        RAISE EXCEPTION 'You can edit only messages you sent.'
            USING ERRCODE='42501';
    END IF;

    -- Protect the existing stored payload too: a forged RPC call must not
    -- replace a voice-note or file reference with ordinary text.
    IF pg_catalog.left(v_message.content,pg_catalog.char_length('BMVOICE1:'))='BMVOICE1:'
       OR pg_catalog.left(v_message.content,pg_catalog.char_length('BMATTACH1:'))='BMATTACH1:' THEN
        RAISE EXCEPTION 'Voice messages and attachments cannot be edited as text.'
            USING ERRCODE='22023';
    END IF;

    IF v_message.group_id IS NOT NULL THEN
        IF v_message.receiver_id IS NOT NULL OR v_message.recipient_id IS NOT NULL THEN
            RAISE EXCEPTION 'This group message has an invalid conversation scope.'
                USING ERRCODE='42501';
        END IF;

        IF NOT (
            public.is_approved_group_member(v_message.group_id)
            OR EXISTS (
                SELECT 1
                  FROM public.groups g
                 WHERE g.id=v_message.group_id
                   AND public.can_manage_church_content(g.church_id)
            )
        ) THEN
            RAISE EXCEPTION 'You no longer have access to this group conversation.'
                USING ERRCODE='42501';
        END IF;
    ELSE
        IF v_message.receiver_id IS NULL
           OR COALESCE(v_message.department,'general')<>'general'
           OR (v_message.recipient_id IS NOT NULL
               AND v_message.recipient_id IS DISTINCT FROM v_message.receiver_id)
           OR NOT public.can_access_direct_message(
               v_message.sender_id,
               v_message.receiver_id
           ) THEN
            RAISE EXCEPTION 'This direct conversation is not eligible for editing.'
                USING ERRCODE='42501';
        END IF;
    END IF;

    RETURN QUERY
    UPDATE public.messages AS message
       SET content=v_new_content,
           edited_at=pg_catalog.clock_timestamp()
     WHERE message.id=p_message_id
     RETURNING message.id, message.content, message.edited_at;
END;
$function$;

ALTER FUNCTION public.edit_my_message(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.edit_my_message(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.edit_my_message(uuid,text) TO authenticated;
