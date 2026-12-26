CREATE OR REPLACE FUNCTION private.validate_message_reply_scope()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_parent public.messages%ROWTYPE;
BEGIN
    IF NEW.reply_to_message_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT m.*
      INTO v_parent
      FROM public.messages m
     WHERE m.id=NEW.reply_to_message_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The message you are replying to no longer exists.'
            USING ERRCODE='23503';
    END IF;

    IF NEW.group_id IS NOT NULL THEN
        IF v_parent.group_id IS DISTINCT FROM NEW.group_id THEN
            RAISE EXCEPTION 'A group reply must reference a message in the same group.'
                USING ERRCODE='42501';
        END IF;
    ELSE
        IF v_parent.group_id IS NOT NULL
           OR NEW.sender_id IS NULL
           OR NEW.receiver_id IS NULL
           OR NOT (
              (v_parent.sender_id=NEW.sender_id AND v_parent.receiver_id=NEW.receiver_id)
              OR
              (v_parent.sender_id=NEW.receiver_id AND v_parent.receiver_id=NEW.sender_id)
           )
           OR COALESCE(v_parent.department,'general')
                IS DISTINCT FROM COALESCE(NEW.department,'general') THEN
            RAISE EXCEPTION 'A direct-message reply must reference a message in the same conversation and department.'
                USING ERRCODE='42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.validate_message_reply_scope() OWNER TO postgres;
