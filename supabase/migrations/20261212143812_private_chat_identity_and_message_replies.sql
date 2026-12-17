-- Private group-chat identities are deliberately separate from church-owned public identity.
CREATE TABLE IF NOT EXISTS private.chat_identities (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    display_name text NOT NULL,
    avatar_path text,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT chat_identities_display_name_length_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(display_name)) BETWEEN 2 AND 80)
);
ALTER TABLE private.chat_identities ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.chat_identities FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'chat-identity-photos', 'chat-identity-photos', false, 2097152,
    ARRAY['image/jpeg','image/png','image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET public=false, file_size_limit=2097152, allowed_mime_types=EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS chat_identity_photos_upload_owner ON storage.objects;
CREATE POLICY chat_identity_photos_upload_owner ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
    bucket_id='chat-identity-photos'
    AND (storage.foldername(storage.objects.name))[1]=(SELECT auth.uid())::text
    AND storage.objects.name ~ (
        '^'||(SELECT auth.uid())::text||'/chat-identity-[A-Za-z0-9-]+\\.(jpg|png|webp)$'
    )
    AND EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id=(SELECT auth.uid()) AND p.status='active'
          AND COALESCE(p.is_blocked,false)=false
    )
);

DROP POLICY IF EXISTS chat_identity_photos_read_authorized_groups ON storage.objects;
CREATE POLICY chat_identity_photos_read_authorized_groups ON storage.objects
FOR SELECT TO authenticated
USING (
    bucket_id='chat-identity-photos'
    AND (storage.foldername(storage.objects.name))[1] ~*
        '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND (
        (storage.foldername(storage.objects.name))[1]=(SELECT auth.uid())::text
        OR EXISTS (
            SELECT 1
            FROM public.group_members viewer_membership
            INNER JOIN public.group_members owner_membership
                ON owner_membership.group_id=viewer_membership.group_id
            INNER JOIN public.groups g ON g.id=viewer_membership.group_id
            INNER JOIN public.profiles viewer_profile ON viewer_profile.id=viewer_membership.user_id
            INNER JOIN public.profiles owner_profile ON owner_profile.id=owner_membership.user_id
            INNER JOIN public.churches c ON c.id=g.church_id
            WHERE viewer_membership.user_id=(SELECT auth.uid())
              AND owner_membership.user_id=(storage.foldername(storage.objects.name))[1]::uuid
              AND viewer_membership.status='approved'
              AND owner_membership.status='approved'
              AND viewer_profile.status='active'
              AND COALESCE(viewer_profile.is_blocked,false)=false
              AND owner_profile.status='active'
              AND COALESCE(owner_profile.is_blocked,false)=false
              AND c.status='approved'
              AND (
                  public.is_approved_group_member(g.id)
                  OR private.can_manage_group_membership(g.id)
              )
        )
    )
);

DROP POLICY IF EXISTS chat_identity_photos_delete_owner ON storage.objects;
CREATE POLICY chat_identity_photos_delete_owner ON storage.objects
FOR DELETE TO authenticated
USING (
    bucket_id='chat-identity-photos'
    AND (storage.foldername(storage.objects.name))[1]=(SELECT auth.uid())::text
);

CREATE OR REPLACE FUNCTION public.get_my_chat_identity()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id=v_actor_id AND p.status='active'
          AND COALESCE(p.is_blocked,false)=false
    ) THEN
        RAISE EXCEPTION 'An active signed-in account is required.' USING ERRCODE='42501';
    END IF;
    SELECT pg_catalog.jsonb_build_object('display_name',ci.display_name,'avatar_path',ci.avatar_path)
      INTO v_result FROM private.chat_identities ci WHERE ci.user_id=v_actor_id;
    RETURN COALESCE(v_result,pg_catalog.jsonb_build_object('display_name',NULL,'avatar_path',NULL));
END;
$function$;
ALTER FUNCTION public.get_my_chat_identity() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_chat_identity() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_chat_identity() TO authenticated;

CREATE OR REPLACE FUNCTION public.update_my_chat_identity(
    p_display_name text, p_avatar_path text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_display_name,'')),'');
    v_avatar_path text := NULLIF(pg_catalog.btrim(COALESCE(p_avatar_path,'')),'');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE='42501';
    END IF;
    SELECT p.role INTO v_role
    FROM public.profiles p
    WHERE p.id=v_actor_id AND p.status='active'
      AND COALESCE(p.is_blocked,false)=false;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked account is required.' USING ERRCODE='42501';
    END IF;
    IF v_name IS NULL OR pg_catalog.length(v_name)<2 OR pg_catalog.length(v_name)>80
       OR v_name ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Your group-chat name must contain 2 to 80 characters.' USING ERRCODE='22023';
    END IF;
    IF v_role='church_admin' AND v_avatar_path IS NULL THEN
        RAISE EXCEPTION 'Church Admins must add a personal chat photo so group members can identify them.' USING ERRCODE='22023';
    END IF;
    IF v_avatar_path IS NOT NULL THEN
        IF v_avatar_path !~ ('^'||v_actor_id::text||'/chat-identity-[A-Za-z0-9-]+\\.(jpg|png|webp)$') THEN
            RAISE EXCEPTION 'The personal chat photo path is invalid.' USING ERRCODE='42501';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM storage.objects o
            WHERE o.bucket_id='chat-identity-photos'
              AND o.name=v_avatar_path
              AND o.owner=v_actor_id
        ) THEN
            RAISE EXCEPTION 'The uploaded personal chat photo could not be verified.' USING ERRCODE='42501';
        END IF;
    END IF;
    INSERT INTO private.chat_identities(user_id,display_name,avatar_path,updated_at)
    VALUES(v_actor_id,v_name,v_avatar_path,pg_catalog.clock_timestamp())
    ON CONFLICT(user_id) DO UPDATE
       SET display_name=EXCLUDED.display_name,
           avatar_path=EXCLUDED.avatar_path,
           updated_at=EXCLUDED.updated_at;
    RETURN pg_catalog.jsonb_build_object('display_name',v_name,'avatar_path',v_avatar_path);
END;
$function$;
ALTER FUNCTION public.update_my_chat_identity(text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_chat_identity(text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_my_chat_identity(text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_group_member_roster_v2(p_group_id uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text,chat_avatar_path text,role text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR (NOT public.is_approved_group_member(p_group_id)
           AND NOT private.can_manage_group_membership(p_group_id)) THEN
        RAISE EXCEPTION 'You are not authorized to view this group roster.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT p.id,
        CASE WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
             ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member') END,
        CASE WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
             ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member') END,
        CASE WHEN p.role='church_admin' OR ci.avatar_path IS NOT NULL THEN NULL ELSE p.avatar_url END,
        ci.avatar_path,
        p.role
    FROM public.group_members gm
    INNER JOIN public.profiles p ON p.id=gm.user_id
    LEFT JOIN private.chat_identities ci ON ci.user_id=p.id
    WHERE gm.group_id=p_group_id AND gm.status='approved'
    ORDER BY CASE WHEN p.role='church_admin' THEN 0 ELSE 1 END,
             COALESCE(ci.display_name,p.display_name,p.full_name);
END;
$function$;
ALTER FUNCTION public.get_group_member_roster_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_group_member_roster_v2(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid) TO authenticated;

COMMENT ON TABLE private.chat_identities IS
'Private per-account identity used only in authorized fellowship group conversations; does not replace a church-owned public identity.';
COMMENT ON FUNCTION public.get_group_member_roster_v2(uuid) IS
'Returns group-scoped member identities. Church Admin names and photos come from private chat identity, never from the church public name/logo.';

ALTER TABLE public.messages ADD COLUMN IF NOT EXISTS reply_to_message_id uuid;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid='public.messages'::regclass
          AND conname='messages_reply_to_message_id_fkey'
    ) THEN
        ALTER TABLE public.messages
            ADD CONSTRAINT messages_reply_to_message_id_fkey
            FOREIGN KEY(reply_to_message_id) REFERENCES public.messages(id) ON DELETE SET NULL;
    END IF;
END;
$$;
CREATE INDEX IF NOT EXISTS messages_reply_to_message_id_idx
    ON public.messages(reply_to_message_id) WHERE reply_to_message_id IS NOT NULL;

CREATE OR REPLACE FUNCTION private.validate_message_reply_scope()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_parent public.messages%ROWTYPE;
BEGIN
    IF NEW.reply_to_message_id IS NULL THEN RETURN NEW; END IF;
    SELECT m.* INTO v_parent FROM public.messages m WHERE m.id=NEW.reply_to_message_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The message you are replying to no longer exists.' USING ERRCODE='23503';
    END IF;
    IF NEW.group_id IS NOT NULL THEN
        IF v_parent.group_id IS DISTINCT FROM NEW.group_id THEN
            RAISE EXCEPTION 'A group reply must reference a message in the same group.' USING ERRCODE='42501';
        END IF;
    ELSE
        IF v_parent.group_id IS NOT NULL
           OR NEW.sender_id IS NULL OR NEW.receiver_id IS NULL
           OR NOT (
              (v_parent.sender_id=NEW.sender_id AND v_parent.receiver_id=NEW.receiver_id)
              OR (v_parent.sender_id=NEW.receiver_id AND v_parent.receiver_id=NEW.sender_id)
           )
           OR COALESCE(v_parent.department,'general') IS DISTINCT FROM COALESCE(NEW.department,'general')
           OR COALESCE(v_parent.recipient_id,v_parent.receiver_id)
                IS DISTINCT FROM COALESCE(NEW.recipient_id,NEW.receiver_id) THEN
            RAISE EXCEPTION 'A direct-message reply must reference a message in the same conversation and department.' USING ERRCODE='42501';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS messages_validate_reply_scope ON public.messages;
CREATE TRIGGER messages_validate_reply_scope
BEFORE INSERT OR UPDATE OF reply_to_message_id,group_id,sender_id,receiver_id,recipient_id,department
ON public.messages FOR EACH ROW
EXECUTE FUNCTION private.validate_message_reply_scope();
COMMENT ON COLUMN public.messages.reply_to_message_id IS
'Optional reply target. The database trigger restricts replies to the same group or direct conversation and department.';
