-- BelieversMeet: church-owned public identity for Church Admin accounts.
-- Private authentication and role audit continue to use the real auth user ID/email.
-- The public profile name/avatar for a church applicant or Church Admin always
-- comes from the linked church record, not the administrator's personal name.

BEGIN;

CREATE OR REPLACE FUNCTION public.enforce_church_owned_profile_identity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_name text;
    v_church_logo text;
    v_is_church_applicant boolean := false;
BEGIN
    IF NEW.role = 'church_admin' AND NEW.church_id IS NULL THEN
        RAISE EXCEPTION 'A Church Admin profile must be linked to a church.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.church_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT c.name, c.logo_url,
           (c.applicant_user_id = NEW.id)
      INTO v_church_name, v_church_logo, v_is_church_applicant
      FROM public.churches AS c
     WHERE c.id = NEW.church_id;

    IF NOT FOUND THEN
        IF NEW.role = 'church_admin' THEN
            RAISE EXCEPTION 'The Church Admin identity could not be resolved to a church.'
                USING ERRCODE = '23503';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.role = 'church_admin' OR v_is_church_applicant IS TRUE THEN
        NEW.full_name := v_church_name;
        NEW.display_name := v_church_name;
        NEW.avatar_url := NULLIF(v_church_logo, '');
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.enforce_church_owned_profile_identity()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_enforce_church_owned_profile_identity
ON public.profiles;

CREATE TRIGGER trg_enforce_church_owned_profile_identity
BEFORE INSERT OR UPDATE OF church_id, role, full_name, display_name, avatar_url
ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION public.enforce_church_owned_profile_identity();


CREATE OR REPLACE FUNCTION public.sync_church_owned_profile_identity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF OLD.name IS DISTINCT FROM NEW.name
       OR OLD.logo_url IS DISTINCT FROM NEW.logo_url
       OR OLD.applicant_user_id IS DISTINCT FROM NEW.applicant_user_id THEN

        UPDATE public.profiles AS p
           SET full_name = NEW.name,
               display_name = NEW.name,
               avatar_url = NULLIF(NEW.logo_url, '')
         WHERE p.church_id = NEW.id
           AND (
               p.role = 'church_admin'
               OR p.id = NEW.applicant_user_id
           )
           AND (
               p.full_name IS DISTINCT FROM NEW.name
               OR p.display_name IS DISTINCT FROM NEW.name
               OR p.avatar_url IS DISTINCT FROM NULLIF(NEW.logo_url, '')
           );

        -- Keep Supabase user metadata consistent for any legacy UI that reads it.
        -- No personal administrator name is retained as the public account label.
        UPDATE auth.users AS u
           SET raw_user_meta_data =
               COALESCE(u.raw_user_meta_data, '{}'::jsonb)
               || pg_catalog.jsonb_build_object(
                   'full_name', NEW.name,
                   'display_name', NEW.name
               )
         WHERE u.id IN (
             SELECT p.id
               FROM public.profiles AS p
              WHERE p.church_id = NEW.id
                AND (p.role = 'church_admin' OR p.id = NEW.applicant_user_id)
         );
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.sync_church_owned_profile_identity()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_sync_church_owned_profile_identity
ON public.churches;

CREATE TRIGGER trg_sync_church_owned_profile_identity
AFTER UPDATE OF name, logo_url, applicant_user_id
ON public.churches
FOR EACH ROW
EXECUTE FUNCTION public.sync_church_owned_profile_identity();


-- Backfill existing Church Admins and current church applicants so their
-- profile cards, public profile pages and workspace avatar use the church brand.
UPDATE public.profiles AS p
   SET full_name = c.name,
       display_name = c.name,
       avatar_url = NULLIF(c.logo_url, '')
  FROM public.churches AS c
 WHERE p.church_id = c.id
   AND (p.role = 'church_admin' OR p.id = c.applicant_user_id)
   AND (
       p.full_name IS DISTINCT FROM c.name
       OR p.display_name IS DISTINCT FROM c.name
       OR p.avatar_url IS DISTINCT FROM NULLIF(c.logo_url, '')
   );

UPDATE auth.users AS u
   SET raw_user_meta_data =
       COALESCE(u.raw_user_meta_data, '{}'::jsonb)
       || pg_catalog.jsonb_build_object(
           'full_name', c.name,
           'display_name', c.name
       )
  FROM public.profiles AS p
  JOIN public.churches AS c
    ON c.id = p.church_id
 WHERE u.id = p.id
   AND (p.role = 'church_admin' OR p.id = c.applicant_user_id);


-- Only the active Church Admin of an approved church may change its logo.
-- The RPC accepts only an HTTPS URL produced by the existing public avatars bucket.
CREATE OR REPLACE FUNCTION public.update_my_church_logo(p_logo_url text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_role text;
    v_profile_status text;
    v_is_blocked boolean;
    v_church_status text;
    v_logo_url text := NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF v_logo_url IS NOT NULL
       AND (
           pg_catalog.length(v_logo_url) > 1200
           OR v_logo_url !~* '^https://'
       ) THEN
        RAISE EXCEPTION 'Church logos must use a valid HTTPS URL no longer than 1200 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.role, p.status, COALESCE(p.is_blocked, false), c.status
      INTO v_church_id, v_role, v_profile_status, v_is_blocked, v_church_status
      FROM public.profiles AS p
      JOIN public.churches AS c
        ON c.id = p.church_id
     WHERE p.id = v_actor_id
     FOR UPDATE OF p;

    IF NOT FOUND
       OR v_church_id IS NULL
       OR v_role IS DISTINCT FROM 'church_admin'
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE
       OR v_church_status IS DISTINCT FROM 'approved'
    THEN
        RAISE EXCEPTION 'Only an active Church Admin of an approved church can update the church logo.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.churches
       SET logo_url = v_logo_url
     WHERE id = v_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The linked church record could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN TRUE;
END;
$function$;

REVOKE ALL ON FUNCTION public.update_my_church_logo(text)
FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.update_my_church_logo(text)
TO authenticated;

COMMENT ON FUNCTION public.update_my_church_logo(text)
IS 'Updates the authenticated Church Admin church logo. The matching public profile identity is synchronized automatically.';

COMMIT;
