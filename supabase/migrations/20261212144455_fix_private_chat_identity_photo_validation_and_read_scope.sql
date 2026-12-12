CREATE OR REPLACE FUNCTION public.update_my_chat_identity(
    p_display_name text,
    p_avatar_path text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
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
        IF v_avatar_path !~ ('^'||v_actor_id::text||'/chat-identity-[A-Za-z0-9-]+[.](jpg|png|webp)$') THEN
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

DROP POLICY IF EXISTS chat_identity_photos_upload_owner ON storage.objects;
CREATE POLICY chat_identity_photos_upload_owner ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
    bucket_id='chat-identity-photos'
    AND (storage.foldername(storage.objects.name))[1]=(SELECT auth.uid())::text
    AND storage.objects.name ~ (
        '^'||(SELECT auth.uid())::text||'/chat-identity-[A-Za-z0-9-]+[.](jpg|png|webp)$'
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
            FROM public.group_members owner_membership
            INNER JOIN public.groups g ON g.id=owner_membership.group_id
            INNER JOIN public.profiles owner_profile ON owner_profile.id=owner_membership.user_id
            INNER JOIN public.churches c ON c.id=g.church_id
            WHERE owner_membership.user_id=(storage.foldername(storage.objects.name))[1]::uuid
              AND owner_membership.status='approved'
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

COMMENT ON POLICY chat_identity_photos_upload_owner ON storage.objects
IS 'Only the signed-in account can upload its own 2 MB JPG, PNG or WebP group-chat profile photo.';
COMMENT ON POLICY chat_identity_photos_read_authorized_groups ON storage.objects
IS 'The photo owner, approved members of groups shared with the owner, or authorized group managers can read a private group-chat profile photo.';
