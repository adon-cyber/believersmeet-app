CREATE OR REPLACE FUNCTION public.update_my_profile(
    p_full_name text,
    p_home_cell text,
    p_favorite_scripture text,
    p_bio text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_role text;
    v_status text;
    v_is_blocked boolean;
    v_is_church_applicant boolean := false;
    v_full_name text := NULLIF(pg_catalog.btrim(COALESCE(p_full_name, '')), '');
    v_home_cell text := NULLIF(pg_catalog.btrim(COALESCE(p_home_cell, '')), '');
    v_favorite_scripture text := NULLIF(pg_catalog.btrim(COALESCE(p_favorite_scripture, '')), '');
    v_bio text := NULLIF(pg_catalog.btrim(COALESCE(p_bio, '')), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        p.role,
        p.status,
        COALESCE(p.is_blocked, false),
        COALESCE(c.applicant_user_id = v_actor_id, false)
      INTO
        v_role,
        v_status,
        v_is_blocked,
        v_is_church_applicant
      FROM public.profiles AS p
      LEFT JOIN public.churches AS c
        ON c.id = p.church_id
     WHERE p.id = v_actor_id
     FOR UPDATE OF p;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your member profile could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_status IS DISTINCT FROM 'active' OR v_is_blocked IS TRUE THEN
        RAISE EXCEPTION 'Only active, unblocked accounts can update profile details.'
            USING ERRCODE = '42501';
    END IF;

    IF v_role = 'church_admin' THEN
        RAISE EXCEPTION 'The public identity for a Church Admin is controlled by the linked church profile.'
            USING ERRCODE = '42501';
    END IF;

    IF v_full_name IS NULL OR pg_catalog.char_length(v_full_name) < 2 THEN
        RAISE EXCEPTION 'Enter a name containing at least 2 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.char_length(v_full_name) > 120 THEN
        RAISE EXCEPTION 'Your name cannot exceed 120 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_home_cell IS NOT NULL AND pg_catalog.char_length(v_home_cell) > 160 THEN
        RAISE EXCEPTION 'Your home cell or fellowship cannot exceed 160 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_favorite_scripture IS NOT NULL AND pg_catalog.char_length(v_favorite_scripture) > 180 THEN
        RAISE EXCEPTION 'Your scripture reference cannot exceed 180 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_bio IS NOT NULL AND pg_catalog.char_length(v_bio) > 1000 THEN
        RAISE EXCEPTION 'Your bio cannot exceed 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    UPDATE public.profiles AS p
       SET full_name = CASE
               WHEN v_is_church_applicant THEN p.full_name
               ELSE v_full_name
           END,
           home_cell = v_home_cell,
           favorite_scripture = v_favorite_scripture,
           bio = v_bio
     WHERE p.id = v_actor_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your profile details could not be saved.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN TRUE;
END;
$function$;

ALTER FUNCTION public.update_my_profile(text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_profile(text, text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_my_profile(text, text, text, text)
    TO authenticated;

COMMENT ON FUNCTION public.update_my_profile(text, text, text, text)
IS 'Updates only the authenticated active member profile fields. Role, church, email, avatar, and church-owned identity remain protected.';
