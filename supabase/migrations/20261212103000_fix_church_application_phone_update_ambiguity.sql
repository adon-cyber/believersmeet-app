-- Fix ambiguous church_id references in the Church Admin submission wrappers.
-- The RETURNS TABLE output variable is also named church_id, so every profiles
-- column used by the UPDATE must be qualified with its target-table alias.
-- Preserve existing validation, SECURITY DEFINER, empty search_path and ACLs.

CREATE OR REPLACE FUNCTION public.submit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE(church_id uuid, join_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_phone text := pg_catalog.regexp_replace(
        pg_catalog.btrim(COALESCE(p_admin_phone, '')),
        '[^0-9+]', '', 'g'
    );
    v_church_id uuid;
    v_updated_rows integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting a church application.'
            USING ERRCODE = '42501';
    END IF;

    IF v_phone !~ '^\\+?[0-9]{7,15}$' THEN
        RAISE EXCEPTION 'Enter a valid administrator contact number with 7 to 15 digits. Include the country code where possible.'
            USING ERRCODE = '22023';
    END IF;

    SELECT submitted.church_id
      INTO v_church_id
      FROM public.submit_church_application(
          p_name,
          p_location,
          p_address,
          p_logo_url,
          p_admin_position,
          p_country_code,
          p_billing_currency
      ) AS submitted
     LIMIT 1;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'The church application could not be created.'
            USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.profiles AS applicant_profile
       SET phone = v_phone
     WHERE applicant_profile.id = v_actor_id
       AND applicant_profile.church_id = v_church_id
       AND applicant_profile.role = 'member';

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The applicant contact number could not be saved. The application has not been completed.'
            USING ERRCODE = '42501';
    END IF;

    -- A join code is created internally but is not released until approval.
    RETURN QUERY SELECT v_church_id, NULL::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.resubmit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE(church_id uuid, join_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_phone text := pg_catalog.regexp_replace(
        pg_catalog.btrim(COALESCE(p_admin_phone, '')),
        '[^0-9+]', '', 'g'
    );
    v_church_id uuid;
    v_updated_rows integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before resubmitting a church application.'
            USING ERRCODE = '42501';
    END IF;

    IF v_phone !~ '^\\+?[0-9]{7,15}$' THEN
        RAISE EXCEPTION 'Enter a valid administrator contact number with 7 to 15 digits. Include the country code where possible.'
            USING ERRCODE = '22023';
    END IF;

    SELECT submitted.church_id
      INTO v_church_id
      FROM public.resubmit_church_application(
          p_name,
          p_location,
          p_address,
          p_logo_url,
          p_admin_position,
          p_country_code,
          p_billing_currency
      ) AS submitted
     LIMIT 1;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'The church application could not be resubmitted.'
            USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.profiles AS applicant_profile
       SET phone = v_phone
     WHERE applicant_profile.id = v_actor_id
       AND applicant_profile.church_id = v_church_id
       AND applicant_profile.role = 'member';

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The applicant contact number could not be saved. The resubmission has not been completed.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY SELECT v_church_id, NULL::text;
END;
$function$;
