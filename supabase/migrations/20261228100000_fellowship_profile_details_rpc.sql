-- Return a complete but public-safe Fellowship Connect member profile.
-- Other members' profile rows remain protected by profiles RLS. This RPC only
-- exposes members already visible in the caller's approved chat directory.
CREATE OR REPLACE FUNCTION public.get_fellowship_profile_details(p_user_id uuid)
RETURNS TABLE (
    id uuid,
    full_name text,
    avatar_url text,
    church_id uuid,
    church_name text,
    church_logo_url text,
    home_cell text,
    favorite_scripture text,
    bio text,
    is_verified boolean,
    connection_status text,
    connection_requester_id uuid
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        target.id,
        target.full_name,
        target.avatar_url,
        target.church_id,
        COALESCE(church.name, 'Approved church') AS church_name,
        church.logo_url AS church_logo_url,
        target.home_cell,
        target.favorite_scripture,
        target.bio,
        target.is_verified,
        directory.connection_status,
        directory.connection_requester_id
    FROM public.profiles AS actor
    INNER JOIN public.profiles AS target
        ON target.id = p_user_id
    INNER JOIN LATERAL (
        SELECT d.id, d.connection_status, d.connection_requester_id
          FROM public.get_chat_directory(true) AS d
         WHERE d.id = target.id

        UNION ALL

        SELECT d.id, d.connection_status, d.connection_requester_id
          FROM public.get_chat_directory(false) AS d
         WHERE d.id = target.id
    ) AS directory
        ON directory.id = target.id
    LEFT JOIN public.church_directory AS church
        ON church.id = target.church_id
    WHERE auth.uid() IS NOT NULL
      AND actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) = false
      AND target.status = 'active'
      AND COALESCE(target.is_blocked, false) = false
      AND target.id <> actor.id;
$function$;

ALTER FUNCTION public.get_fellowship_profile_details(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_fellowship_profile_details(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_fellowship_profile_details(uuid) TO authenticated;

COMMENT ON FUNCTION public.get_fellowship_profile_details(uuid)
IS 'Returns public Fellowship Connect profile details only for members present in the caller-approved chat directory. Private email and phone fields are never returned.';
