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
    SELECT g.church_id
      INTO v_church_id
      FROM public.groups g
      JOIN public.churches c ON c.id=g.church_id AND c.status='approved'
     WHERE g.id=p_group_id;

    IF auth.uid() IS NULL OR v_church_id IS NULL
       OR (
           NOT public.is_approved_group_member(p_group_id)
           AND NOT private.can_manage_group_membership(p_group_id)
       ) THEN
        RAISE EXCEPTION 'You are not authorized to view this group roster.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    WITH group_people AS (
        SELECT gm.user_id
        FROM public.group_members gm
        WHERE gm.group_id=p_group_id
          AND gm.status='approved'
        UNION
        SELECT owner_id.user_id
        FROM public.groups g
        CROSS JOIN LATERAL (
            VALUES (g.created_by),(g.leader_user_id),(g.group_admin_user_id)
        ) AS owner_id(user_id)
        WHERE g.id=p_group_id
          AND owner_id.user_id IS NOT NULL
    )
    SELECT
        p.id,
        CASE
            WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
            ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member')
        END AS full_name,
        CASE
            WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
            ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member')
        END AS display_name,
        CASE
            WHEN p.role='church_admin' OR ci.avatar_path IS NOT NULL THEN NULL
            ELSE p.avatar_url
        END AS avatar_url,
        ci.avatar_path AS chat_avatar_path,
        p.role
    FROM group_people gp
    INNER JOIN public.profiles p ON p.id=gp.user_id
    LEFT JOIN private.chat_identities ci ON ci.user_id=p.id
    WHERE p.church_id=v_church_id
      AND p.status='active'
      AND COALESCE(p.is_blocked,false)=false
    ORDER BY CASE WHEN p.role='church_admin' THEN 0 ELSE 1 END,
             COALESCE(ci.display_name,p.display_name,p.full_name);
END;
$function$;

ALTER FUNCTION public.get_group_member_roster_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_group_member_roster_v2(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid) TO authenticated;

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
            FROM public.groups g
            INNER JOIN public.churches c ON c.id=g.church_id
            INNER JOIN public.profiles owner_profile
                ON owner_profile.id=(storage.foldername(storage.objects.name))[1]::uuid
            WHERE c.status='approved'
              AND owner_profile.church_id=g.church_id
              AND owner_profile.status='active'
              AND COALESCE(owner_profile.is_blocked,false)=false
              AND (
                  owner_profile.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
                  OR EXISTS (
                      SELECT 1 FROM public.group_members gm
                      WHERE gm.group_id=g.id
                        AND gm.user_id=owner_profile.id
                        AND gm.status='approved'
                  )
              )
              AND (
                  public.is_approved_group_member(g.id)
                  OR private.can_manage_group_membership(g.id)
              )
        )
    )
);

COMMENT ON FUNCTION public.get_group_member_roster_v2(uuid) IS
'Returns approved members plus the group creator, appointed leader and assigned group admin. Church Admin identity in group chat is private and never replaced with the church public name/logo.';
COMMENT ON POLICY chat_identity_photos_read_authorized_groups ON storage.objects
IS 'An approved group member or authorized group manager may read private chat photos for approved members and designated group leaders/admins of that same approved church.';
